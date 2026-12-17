# Hashd Architecture Notes

This document captures architecture rules that affect product behavior and
distribution. It is the public reference for rules that customer-facing docs,
developer docs, and release artifacts may cite.

## Client And Server Boundary

`hashd` is a thin Go client. Operator-visible diagnostics, queries, and mutations
go through the hashd-server REST API. Local mode means the client and server
run on the same host. Remote mode means the client runs elsewhere. Both modes
use the same code path.

UI clients, including the TUI and Telegram bot, do not directly mutate entity
state. They dispatch through server endpoints and react to published events.

Two clients run inside the server and carry out operator verbs with no REST
request of their own: the assistant's acting tools on `/mcp` (`mcpReads.Approve`,
`Reject`, `Answer`, `Merge`, `server/internal/api/mcp.go`) and the Approve,
Reject, Answer and Merge controls on a story alert's Slack direct message
(`HandleSlackInteraction`, `server/internal/api/slack_actions.go`). Each takes
the route's ownership decision first (`scoped`, then `changeContext`) and then
calls the route's own function -- approve: `approveStory`; reject:
`rejectWorkstream`; answer: `answerStory` or `answerWorkstream`; merge:
`mergePreflight`, then `mergeWorkstreamRoute` -- as the person it acts for, so
every guard, refusal and event attribution is the route's. Slack runs the
tools' own sequences (`mcpReads.approve`, `reject`, `answer`, `merge`) without
the tool mark (`withToolCall`), so its refusals read as the route gives them to
the CLI and Web. Reject and answer take their text from a Slack form the click
opens; its submission runs the sequence. The person is the hashd user linked to the clicking Slack account,
attached with `WithIdentity` as the auth middleware attaches a credential's
user, and the controls a message carries are the `available_actions` rows
`GET /stories/{ref}/show` served its recipient when it was sent.

The TUI SPEC viewer follows server-resolved file references using the document's
`head_sha` with the existing file-at-ref endpoint. Its Markdown library matches
rendered href encoding and navigates heading anchors; it never resolves repository
paths. Esc cancels the pending Textual worker and restores the original document.
Directory browsing and further repository links from a followed file are not
offered. Missing references, unavailable inline text, failed reads and anchors the
renderer cannot locate are reported separately. These reads acquire no edit lock.

Managed REQS/SPEC editing takes no lock while typing: the TUI and Web editors edit
a private copy. On Save the editor (web or TUI) takes the per-document lock under
a token of its own, waiting in bounded rounds that say who holds it (each round
rejoins the queue; "back to editing" withdraws the token and sends nothing),
then writes with `lock_token` and gives the token back; the CLI's `set` uses the
bounded `/projects/{name}/{doc}/set` route, which does the same in one request.
Either way the server renews the lease for the whole write. The save reads the base
(`base_head_sha`, a full commit id on the document's own history) from git and
three-way merges the draft with the document as it is now (`git merge-file`,
`api/document_merge.go`). Non-overlapping edits are combined and committed, and
the combined text and new head are returned for the editor to adopt. Editors
are read-only while a save is out, so what they adopt is exactly what they sent,
and every failure hands editing back with the draft and its base; overlapping
ones are refused (409 `project.document.merge_conflict`, carrying each overlapping
region's base/current/draft text), nothing is written, and the editor keeps the
draft and its base. Resolving an overlap in the editors is deferred work. The merged result passes the same checks a direct save does,
including REQS WIP blocks compared with the current document. The CLI's
`lock/refresh/unlock` fences are unchanged. TUI shares `ReqsEditorScreen` for the two document kinds;
only REQS renders WIP ownership boundaries. Project file/reference viewers match
normalized configured paths within the project repository and link to the current
protected document, keeping their historical reads separate. SPEC writes document
implemented behavior and do not modify requirements or story ACs. Ordinary source
editing and its review/commit handoff are separate from this document workflow.

Connector settings reuse the request's `settingsSchema`: `connectorSection`
reads existing host `ConfigSection` capabilities lazily, under the request context,
and shares the declarations between dotted-key resolution and batch validation.
Core settings retain their schema/scope guards. Connector object updates use
`DeepMerge` inside `UpdateProjectConfigRaw`; no additional config store, global
declaration cache or credential policy is introduced.

## Team License

Team-license state applies to every team-mode server
(`server/internal/license/standing.go`, `server/internal/api/license.go`);
solo mode reports no license state and refuses nothing. A team server's
license reports (`GET /license`, and the `license` field of `GET /status`)
carry `license_state` (`ok`, `expiring`, `grace`, `lapsed`), `license_grace`
(the day the 14-day period ends) and `license_notice` (one server-composed
sentence naming the date and the `hashd license install` command, printed as
is by the CLI, the Web and the TUI), derived on every read from the
re-verified stored license and the recorded start, so a newly installed
license takes effect at once. A license that includes team mode, expired
or not, anchors the period at its own expiry: an expired one counts its 14
days of grace from that expiry, never from the recorded start. The recorded
start applies only when no installed license includes team mode. That start is
recorded once, at the first start of a team server with no counting license,
as `license_grace_start` beside `license.jwt` in the ops root, never
overwritten; a failed write fails startup. Turning team mode on is never
refused for lack of a license: the server reads its mode at startup, so the
first start in team mode records the start its 14 days count from.

A team server whose `license_state` is `lapsed` refuses
three actions, each with a 403 Diagnostic (source `license.lapsed`) giving
the reason and the `hashd license install` command: starting a new run
(`POST /workstreams/{id}/run`, including an accepted lane story's start, and
`POST /stories/{id}/run` for an approved story), refused before it writes;
inviting a user (the `invite` join link, refused before any user row or
setup key is written); and adding a user after the owner (`hashd admin user
add`). One helper, `Server.licenseLapsedRefusal`
(`server/internal/api/license.go`), serves both routes, the action rows that
offer a run (the workstream's `run` and `run_anyway`, the story's
`start_impl`) and the invite row, so nothing is offered that the server would
refuse. Planning is never refused: new, claimed and quick plans, planning
retry and reopening a story behave as under a valid license. `admin user
add` writes the server database directly and works with the server
stopped, so it asks no server: it derives the state on the host from the
ops root through `license.StandingAt`, the same derivation. In `ok`,
`expiring` and `grace` nothing is refused. Never gated: reads (`GET /status`
and `GET /license` included), running workflows, continuations of work
already running (startup resume, a run parked at a restart hold, slot-queued
work its runner releases, a final-review rerun, an answer that resumes its
run), administrator sign-in and `PUT /license`. A team license installed
with `PUT /license` lifts every refusal on the next request.

The seat limit applies to every team-mode server with an installed license
whose token verifies against this build's keys, whatever its dates: the
limit is that license's `seats` claim. With no license installed, or one
that does not verify, there is no seat limit; the standing above decides
what such a server may do. Every user whose status is not `removed` holds a
seat -- the owner, admins, members and invited users who have not joined
yet (`pending`) -- so an invitation takes its seat when it is sent, and
removing a person (`hashd admin user remove`) frees their seat at once. When
the people holding seats number at least the license's seats, two actions
are refused with a Diagnostic (source `license.seats`) naming the seat count
and the people holding them, and giving `hashd admin user remove <email>`
and the `hashd license install` command: adding a user after the owner
(`hashd admin user add`, exit code 2), inviting an email that is not on
the server or that belongs to a removed user, who takes a seat again
(`POST /network/join-links`, kind `invite`, a 403). Both ask one
check, `license.SeatsRefusal` (`server/internal/license/standing.go`), and
count the seat holders (`CountSeatHolders`) in the same database write that
inserts the user or brings them back, so two adds at once cannot both take the last seat; a
refused add or invite writes nothing. The owner is never refused, and
re-inviting an email already on the server issues a new setup key as
before, so the Network read keeps offering the `invite` row when every seat
is taken. Nothing else checks seats: a license with fewer seats than people
locks nobody out and disables nobody; only new adds and invites are refused
until enough people are removed.

## Forges

Core has one forge-neutral model and vocabulary, and a forge backend under `server/internal/forge/` is the only place that knows its forge's API, words, enums and rules. The principle and the adapter contract a backend implements: [FORGES.md](FORGES.md).

## Build And Test Systems

hashd core has no built-in semantics for any build or test system. Core knows two commands per repo, the build command and the test command, and what their exit codes mean: zero is green; non-zero, a timeout or an unreadable result is red, never green. Core keeps the full output and gives it to the agent as is. Core also applies the generic policies that need no tool knowledge: side-effect paths the operator declares per repo (never staged, restored or cleaned after a run), and one runner for every project command.

Core reads a failed project command's output for one thing only: the system's own reports that a program could not be found, printed by a POSIX shell, env, make or the OS exec. From those reports it names each program whose name is a single plain command word and that is not installed where the command ran (`runflow.MissingProgramsInOutput`).

Tool knowledge lives only in build adapters:

- **Selection.** Per repo, `build.adapters` is `[auto]`, `[none]` or a list. `auto`, the default (also an empty or unset list), detects them on every run: from marker files in the worktree, and from signatures in a command's output. `none` is the generic contract above. A list is exactly those adapters, nothing detected and nothing suggested about tools it leaves out. A repo can have several (a Maven build with a JavaScript frontend uses two). Every run records which it used and why.
- **Boundary.** One interface and a registry, like connectors. Core depends only on the interface; an adapter is added or changed without touching core.
- **Capabilities, a closed and versioned set.** Failure facts read from structured report files, or from the command's kept output where that is the tool's structured report; default side-effect paths; detection, by marker file and by output signature. A new capability is an explicit interface change with its own design.
- **Facts inform, never steer.** An adapter returns data. It has no access to run control and cannot stop a run, skip the fix loop, classify a cause or choose a transition. Core decides from exit codes and its own rules.
- **Structured syntax only.** No adapter parses free-text console output itself. It may run the tool's own official converter on that tool's output (for example `go tool test2json`), never a parser of hashd's own. An output signature only switches an adapter on; its facts still come from what it reads.
- **Libraries.** Third-party formats are read with established libraries (for example JUnit XML through one shared reader that every adapter uses), and matching uses git and established libraries.
- **Commit hooks.** hashd runs a repo's commit hook if one is installed, and never installs hooks on runners.
- **No project change.** An adapter never requires a plugin, reporter or CI change. hashd never changes the project's commands and does not tell the operator to: it adds no flag and no environment variable to them. An adapter reads only what the command, as the operator configured it, already produces, and says what its tool's report gives when it is present. The operator-authorized `COMMIT-TEST_LOG_OWNER-005` producer contract is a narrow exception for hashd's own configured gates: their existing entrypoints may request structured reports and preserve Go events before console filtering. Adapters still consume reports without modifying other projects' commands.

  `scripts/test-report.py` creates a fresh execution directory (under `HASHD_TEST_REPORT_ROOT`, or `test-results/` under the CI cache root), announced as `Test results directory:` / `Test results manifest:`. `execution.json` records schema version, configured entrypoint, working directory, commit and start time. Each attempted invocation owns a `run-*/result.json` with its actual argv, working directory, timestamps, exit code and completion flag. Go reports retain all lifecycle events in `events.jsonl`, plus failure output; pytest writes native JUnit XML without captured passing console logs; shell reports name only scripts actually invoked, in order, stopping at the first failure. Repeated tests and subtests remain separate occurrences. The final `manifest.json` lists those reports and the overall gate exit code; its `complete` flag certifies report completion, independently of pass/fail. Missing manifests, running invocations and unfinished streams are incomplete evidence. An empty report list certifies that no tests ran (for example an empty fast selection or generation failing before any tests execute); the gate exit code still records a failed prerequisite. Report production errors fail the gate. Reports live outside supervisor scratch, contain no duplicate whole-console payload, and remain available for the runner to consume before side-effect cleanup. No configured command string changes are needed.
- **Provenance.** Every failure fact records the adapter, reader and file it came from. Runner stage startup carries the baseline verdict's identity and decision facts. Provisioning reads the evidence at its baseline step, and test and merge recovery read the complete source when publishing it.
- **Execution evidence.** One run record carries the command, commit, suite, process outcome, structured failing tests, bounded console tail and the runner-owned complete-log reference. Merge-gate evidence pairs branch and base run records. Failing tests come from adapter reports or the verified small-model reader (`named_by_model`); a broken expected report refuses comparison. The owning runner keeps the individual test inventory beside the complete console. The server records the invocation, command, tested revision, outcome and decision evidence. Verdict writes reference the acknowledged invocation, and merge-gate failures can reference the paired captures already acknowledged for that run. The runner uses the original reports for comparison. Counts come from adapter report facts or, for uncovered runs, the model reader's existing run object; they are informational only, never a prerequisite for acknowledgement, go-anyway or reuse. The merge-gate base comparison reads the adapter-recorded test count: a recorded zero makes it unproven, and an absent count is reported as such, never inferred from console text. Core does not parse tool-specific summary text. Missing complete logs are reported with a reason; the bounded view is never presented as complete. Terminal-story cleanup uses the shared FSM predicate and reaches every recorded log owner, reporting unreachable runners. The owner also removes the build and test stage logs of the run that copied the console, from the run directory it noted beside the retained log when the command ran. The process outcome records the signal that ended a process (`signal`, for example `SIGKILL`) beside its exit -1; an outcome recorded before signals were kept, exit -1 with no signal, reads as ended by an unnamed signal and is never rewritten. Every build/test stage log (`test.log`, `build.log`, `pre-commit.log`) carries an `=== ENDED ===` block holding the ending statement, `ExecutionProcessOutcome.Ending`, rendered from the execution's recorded process outcome and never from the stage's local result. The stored test output record carries the same ending statement on each execution reference it names (`executions[].ending`). Agent-facing test evidence -- the test stage's output, implementer retry feedback and failure explanation, the stage log and prompts of the test and build judges, merge-gate judge and recovery evidence, and the reviewer's inputs -- points agents at the inline evidence, the stored output's `GET` read (`transcriptstore.OutputReference`) and, beside each execution whose console a runner kept, hashd's read of that complete console (`GET /test-executions/{id}/log`, `transcriptstore.ExecutionConsoleOffer`), forwarded from the owning runner under the run token's existing scope. It never offers a runner's retained console as a file to read; that console's runner and path stay in the failure's operator-facing `help` and in the execution records. A file a prompt does name as readable is granted to the agent at launch, and one that cannot be granted fails the launch with a Diagnostic.
  An individual `GET /test-executions/{id}?include=tests` can fetch the test inventory from the
  recorded runner. If it is unavailable, the response still shows the recorded outcome
  and explains why the inventory could not be read. Older inventories and other
  server-held evidence can still be read through `story-evidence/<sha256>` with digest
  verification. Story closure retires the runner's inventory along with its console.
  It also retires server-held bulk evidence after its last active reference is gone and
  removes stage-call upload copies for assignments whose result is durably recorded.
  Unsettled assignments retain their uploads for recovery.
- **Extensions.** Where a tool's output is poor, hashd defines a documented, versioned results format that any build can write. It is reserved until designed, and a value for it is refused until then.

`hashd project add` proposes a repository's test, build and lint commands from the published `github.com/coderica-labs/ci_detect` package. The lint proposal is withheld when ci_detect's report shows the proposed build or test command already runs it. Specify it only if lint is not already included in the build or test command.

Operator-authorized exception, not a precedent and not to be extended: `server/internal/childenv` sets `UseSharedCompilation=false`, `MSBUILDDISABLENODEREUSE=1` and `DOTNET_CLI_USE_MSBUILD_SERVER=0` for every child that starts inside an active stage fence, project commands included, against the rules that core adds no tool-specific defaults and no environment variables to project commands. Shared .NET compiler and MSBuild servers started in one workstream's fence are otherwise reused by another workstream's build, cannot read its worktree, and fail it with CS1504. The project environment is the off switch: an entry of the same name replaces the default.

The failing-test reader (the `failing_tests` agent stage, STORY-0456) is not an adapter. Failure naming uses adapter reports first, then the failing-test reader: when no adapter names a failure, the reader's exact `(file, test)` pairs become ordinary `testparser.FailureInfo` entries before identities, failure signatures, retry feedback, adjudication, clarification wording, baseline recording/exclusion and merge-gate go-anyway are computed. Both reader calls use the same prompt and answer shape. Names and files are used exactly as returned: no snapping, fuzzy matching, separator normalization or marker trimming; a missing file stays empty. Merge-gate comparison and acceptance keys use the exact pair, and an empty file matches only an empty file. Their source remains labelled "named by model". hashd then checks whether each test name occurs verbatim in the output and whether the reported failed count agrees with the number of named tests. Any mismatch only adds `named by model; not mechanically verified: <why>` to the stage log and existing failure, execution-evidence, baseline-capture and acceptance records; verification never drops a name or withholds its ordinary use. The run's summary lines, failed count and total count are retained in the existing evidence and verdict records as FYI, without display changes. Genuine execution, evidence-delivery and adapter errors retain the same rules for all naming sources. The reader also names the failure's kind -- tests, build or environment -- directly, without a separate evidence line; a failed build asks it for the kind too. An environment failure stops for a person instead of taking a code-fix round, and the kind is labelled "named by model". A re-run reads its own new output: a failing verdict is never reused.

Design: https://github.com/codr1/hashd/issues/2273.

### Build adapters (version 9)

The package is `server/internal/buildadapter`, at `InterfaceVersion` 9. A run hands each adapter the worktree, the command's start time, the command's kept stdout and stderr, and the command as configured, to read and never to change. Version 9 adds the repo's `build.junit_reports` globs to that input (`Run.JUnitReports`), which `buildadapter.Read` reads after the adapters.

- **Choosing adapters.** A single-repo project sets `build.adapters` in `config.yaml`, as a list: `[auto]`, `[none]`, or adapter names. In a multi-repo project each repo row carries its own: `hashd project repo edit <repo> --adapters auto|none|maven,jest`, and `--adapters=` sets auto. The `build.junit_reports` override below is set the same way: `build.junit_reports` for a single-repo project, set whole with `hashd project config set build.junit_reports <glob>...` and cleared with `hashd project config reset build.junit_reports`, and per repo row (`build_junit_reports`) with `hashd project repo edit <repo> --junit-reports <glob>,...`, where `--junit-reports=` clears it. An unknown or repeated name, or `auto`/`none` beside another, is refused when written, and refused again when a run resolves the repo. `build.results_format` is the reserved extension (schema version 1): any value is refused.
- **The `build.junit_reports` override.** The last resort for a report path set in the tool's own config (karma.conf.js `junitReporter.outputDir`/`outputFile`, Cypress `reporterOptions.mochaFile`, Vitest `test.outputFile.junit`, Playwright's junit reporter `outputFile` in `playwright.config`), where no adapter can find it: worktree-relative globs of JUnit XML reports, set in `config.yaml` for a single-repo project and on each repo row of a multi-repo project. They are refused when written and again when a run resolves the repo if a glob is empty, absolute, leaves the worktree, names `.git`, uses pathspec magic or is not a valid glob; a multi-repo project's project-level value is refused, since the setting is per repo. The globs are read through the shared JUnit reader after every test command's adapters, under `auto` and a list, whether or not any adapter is detected or listed, and never under `[none]` (the stage logs that it is not read). They are not read for a build, lint or pre-commit hook command, which writes no test report. A failure read through them carries `build.junit_reports` where an adapter's name goes. A report an adapter reads (including pytest's named `--junitxml` while pytest is read) is left to that adapter, so its cases and count are taken once. Globs that match no report this run make the facts incomplete.
- **Detection (auto).** The run's first stage with nothing carried for the repo (normally provisioning's baseline; a resumed run, a merge-gate retry or a run after a park detects at its first stage) switches on every adapter whose marker file the worktree holds, and adds their default side-effect paths. The result travels with the run, as a field on the existing stage and cycle inputs and results (`buildadapter.Carried`, per repo, across continue-as-new), and every stage gets its adapters through `runflow.StageAdapters`. An adapter whose output signature appears in a command's stdout or stderr is read for that command too and carried from then on; its default paths apply from the next command. Nothing is stored between runs: no table, column or cache file.
- **What the run records.** Each stage that resolves under auto logs `Build adapters: <name> (<marker file> | output: "<signature>"), ...`; a signature hit is also noted in the command's parsed summary, and every failure keeps its adapter as before.
- **What core does with the facts.** Core asks the adapters after each baseline, test-stage, merge-gate, post-rebase fast check and committed-breakage probe run, before the side-effect policy runs, so a report the policy would clean is read first. The merge gate names its failing tests from them in the execution that read them; they are not recorded.
  - Every failure an adapter reads is added to the run's failure list; no failure is read from console text.
  - The facts are *incomplete* when a matched report could not be read (malformed, or over 16 MiB), when one is *stale*, meaning it is older than the run, so something reported on earlier did not report this time, when part of the build that holds tests wrote no report this run (*unreported*), or when the adapter names something else the run shows that its failures may not cover. Incomplete facts never let a baseline exclusion pass, and a baseline whose test failures came with incomplete facts is recorded as `baseline_unparsed`. They reach the run's failure feedback as a Diagnostic (`buildadapter.Facts.Diagnostic`): each cause, and the step that fixes it. An adapter may also report that its failures cannot prove the whole build compiled; a baseline exclusion on such failures applies only beside a build command that passed earlier in the same test-stage run.
  - A stale report also shows up when a subset run (a fast check, say) leaves other modules' reports in place. That run then fails closed.
- **Searching for reports.** Patterns are matched with doublestar. `.git` and `node_modules` are never searched, and a malformed pattern is reported as unreadable.
- **Default side-effect paths.** An adapter's defaults fill only the lists a repo's own `build_side_effects` leaves empty. Declaring a list overrides them.
- **`project add`** prints the adapters each repo's marker files mean, as detected, and that runs switch them on while `build.adapters` is auto; it asks nothing. The server reads the repo and returns them as `detected_adapters` on `POST /projects/detect`, keyed by repo name; the CLI only renders them. An adapter may declare the program it runs in its `Detection` (`Program`), and project add reports it, without refusing, when that program is not installed: listed in the refusal when a command's missing program refuses the add, otherwise as a warning.

**maven.**
- Reads the Surefire and Failsafe XML reports (`**/target/surefire-reports/TEST-*.xml`, `**/target/failsafe-reports/TEST-*.xml`) through the shared JUnit reader (`github.com/joshdk/go-junit`). Maven writes them by default, so the test command needs no change.
- A test's name is `<module>:<class>#<method>`, or `<class>#<method>` in the root module, so two modules' same-named tests stay two. A failure keeps its whole message and trace.
- A module with tests (a `pom.xml` beside `src/test`) that wrote no fresh report this run makes the facts incomplete: it may have failed to build before its tests ran, so a baseline exclusion never passes beside it. A module whose tests are skipped counts the same.
- A module with no test sources that fails to compile writes no report, so the adapter's failures cannot show that every module compiled. A baseline exclusion on its failures therefore applies only when the project's build command (`build_cmd`, such as `mvn -q compile`) passed earlier in the same test-stage run; without one the run stays test failed, and its failure names `build_cmd`.
- Default side-effect path: `**/target/**` as `ignore`.
- Detected by a root or nested `pom.xml`, or by Surefire's `T E S T S` banner in a command's output.

**jest.**
- Reads Jest's own JSON results, `**/jest-results.json`, when the test run writes them. A test's name is `<file> > <describe> > ... > <test>`, its file worktree-relative, and a suite that failed to run is a build failure. A file reported from outside the worktree (Jest in a container that mounts it elsewhere) is named by its longest trailing part that is a file in the worktree; one that ends in none makes the facts incomplete. jest-junit's `file` is placed the same way.
- When no results file exists, reads jest-junit's JUnit XML (`**/junit*.xml`) through the shared reader. Vitest: see **vitest.**
- No default side-effect paths.
- Detected by a `package.json` that depends on `jest`, or by Jest's `Test Suites: ` summary line in a command's output.

**karma.**
- Reads karma-junit-reporter's JUnit XML under its own default file names (`**/TESTS-*.xml`) through the shared reader. `**/junit*.xml` stays with jest, so no report is read by two adapters. A karma.conf whose reporter names `junit.xml` needs `build.junit_reports`.
- A test's name is the shared JUnit naming (`<class>#<name>`), with the browser karma-junit-reporter puts in the classname kept, so one test in two browsers stays two. A failure keeps every failed expectation's whole message and trace, in order (karma-junit-reporter writes one `<failure>` for each).
- Covers a `karma` command and Angular's `ng test`; `ng build` and `ng e2e` are not claimed.
- No default side-effect paths.
- Detected by a root or nested `karma.conf.js`, `.cjs`, `.mjs` or `.ts`, by an `angular.json` with a project whose `architect.test.builder` is a Karma builder (`...:karma`), or by Karma's `[karma-server]: Karma v` start line in a command's output.

**cypress.**
- Reads mocha-junit-reporter's JUnit XML through the shared reader: its default report (`**/test-results.xml`), and the `mochaFile` the test command's reporter options name (`--reporter-options`, `--reporter-options=` or `-o`, the last one named), relative to the worktree, with `[hash]` read as a wildcard. A file both match is read once.
- A named report this run did not write, or one outside the worktree, makes the facts incomplete; the default report is still read.
- Per-spec `[hash]` reports left by earlier runs read as stale until the repo declares their directory in `build_side_effects.clean` (`hashd project repo edit <repo> --clean-path <dir>/**`).
- A test's name is the shared JUnit naming.
- Covers a `cypress` command, and a command that names a `mochaFile`.
- No default side-effect paths.
- Detected by a root or nested `cypress.config.js`, `.cjs`, `.mjs` or `.ts`, or `cypress.json`, or by `cypress run`'s `(Run Starting)` header in a command's output.

**vitest.**
- Reads Vitest's JSON report (Jest-compatible, read by the shared Jest JSON reader) or its JUnit report through the shared reader, at the path the test command's `--outputFile`, `--outputFile.json` or `--outputFile.junit` names (each also as `--opt=value`, the last one named), relative to the command's `--root` (or `-r`) where it names one, else to the worktree. While vitest is read, a report the command names this way is Vitest's alone, whether Vitest runs directly or through a package script: no other adapter (jest's `**/junit*.xml`) reads it. Jest's `--json` takes a bare `--outputFile` too, so a bare one is Vitest's where the command shows Vitest runs (its first word naming `vitest` or `jest` is `vitest`, or it sets Vitest's `--reporter`), even at `jest-results.json`; it is left to the jest adapter where the command shows Jest runs (that first word is `jest`, or it sets Jest's `--json`) or its output carries Jest's `Test Suites: ` line. A command showing neither, such as a package script whose script or Vitest config selects the reporter, has every bare one Vitest's, except a `jest-results.json` while jest is read too, which is left to the jest adapter. A bare `--outputFile` report is read in whichever format it holds. Vitest writes no report under a default name.
- A test's name is `<file> > <describe> > ... > <test>`, its file worktree-relative, in either format; in the JUnit report the file is its suite's name (whatever `classnameTemplate` makes the classname), which Vitest writes relative to its root: the command's `--root`, else the worktree. A JUnit file that is not in the worktree (a root set only in the Vitest config file) is not named, and makes the facts incomplete.
- A command that names both a JSON and a JUnit report has the JSON report read, and the JUnit report only when no JSON report was read, so one run's tests are counted once.
- A path outside the worktree is refused, and makes the facts incomplete. A named report this run did not write adds nothing: the failing-test reader names the failures, as for a run with no report.
- A JUnit path set only in the Vitest config file needs `build.junit_reports`; a JSON path set only there is not read.
- Covers a `vitest` command, and a command that names an `--outputFile` report.
- No default side-effect paths.
- Detected by a `package.json` that depends on `vitest`.

**playwright.**
- Reads Playwright's JSON report (https://playwright.dev/docs/test-reporters, "JSON reporter") from two places. One is the file the test command names through Playwright's `PLAYWRIGHT_JSON_OUTPUT_FILE`, `PLAYWRIGHT_JSON_OUTPUT_NAME` and `PLAYWRIGHT_JSON_OUTPUT_DIR` variables, given as `NAME=value` arguments (`env PLAYWRIGHT_JSON_OUTPUT_NAME=results.json npx playwright test`), the last one given for each winning and an empty one unset. It is resolved as Playwright resolves it: `FILE` overrides the other two; `NAME` is relative to `DIR`; `FILE` and `DIR` are relative to the directory the command runs in, the worktree; and `DIR` alone names no file. The page gives `NAME`'s default directory as "cwd or config directory"; Playwright uses its config's directory, so a `NAME` without a `DIR` is relative to the directory of the `--config` (or `-c`) the playwright command names, else to the worktree. A config's own reporter `outputFile` overrides `NAME` and `DIR`, so such a run writes no named file. The other is the report Playwright prints as the command's whole stdout when no file is named (`npx playwright test --reporter=json`); stdout with any other output mixed in is no report. Playwright writes no report under a default name, so there is no default path.
- A failing test is one whose Playwright outcome is `unexpected`; `expected` (an expected `test.fail()` included), `flaky` (passed on retry) and `skipped` are not, and any other outcome makes the facts incomplete. A test's name is `<file> > <describe> > ... > <test> [<project>]`, its file the report's (relative to its `config.rootDir`) made worktree-relative as jest's is, with ` [<project>]` where it ran in a named project, so one test in two projects stays two. Its message is every error the report records for it, across retries, in order, each kept whole: its message and stack, or, for a thrown value that is not an Error, that value.
- An error Playwright reports outside any test (a spec file that failed to load) is a build failure with its whole message and stack (or its thrown value where it has neither), named by its file where it has one.
- Reads Playwright's JUnit report ("JUnit reporter") through the shared reader, from the same two places: the file the `PLAYWRIGHT_JUNIT_OUTPUT_FILE`, `PLAYWRIGHT_JUNIT_OUTPUT_NAME` and `PLAYWRIGHT_JUNIT_OUTPUT_DIR` variables name, resolved as the JSON ones are, or the command's whole stdout (`npx playwright test --reporter=junit`), which must be the one `<testsuites>` element and nothing else. A command that writes both has the JSON report read, and the JUnit report only when no JSON report was read, so one run's tests are counted once; a JUnit report beside a read JSON one is not read, so it is neither stale nor unreadable. A JUnit case is named as in the JSON report: its file is its suite's name, its titles are its name split at Playwright's ` › `, and its project is its suite's `hostname`. The `[<project>] ` prefix `includeProjectInTestName` puts on a case's name is dropped where the command sets `PLAYWRIGHT_JUNIT_INCLUDE_PROJECT_IN_TEST_NAME` true; set only in `playwright.config` it is not seen, and stays in the name, which keeps the cases distinct but unlike the JSON report's names. Flaky and skipped cases are not failures: Playwright writes no `<failure>` or `<error>` for a flaky case. The JUnit report names files relative to Playwright's `rootDir` without stating it, so a file that is not in the worktree (a `testDir` below it) is not named, and makes the facts incomplete. The JUnit report holds no error outside any test.
- While playwright is read, a report the command names through these variables is Playwright's alone: no other adapter (jest's `**/junit*.xml`, cypress's `**/test-results.xml`, karma's globs) and not `build.junit_reports` reads it.
- A named path outside the worktree is refused, and makes the facts incomplete. A named report this run did not write adds nothing: the failing-test reader names the failures, as for a run with no report.
- A JUnit report whose path is set only in `playwright.config` needs `build.junit_reports`; a JSON report whose path is set only there is not read.
- Covers a `playwright` command, and a command that names a `PLAYWRIGHT_JSON_OUTPUT_*` or `PLAYWRIGHT_JUNIT_OUTPUT_*` variable.
- No default side-effect paths.
- Detected by a `package.json` that depends on `@playwright/test`, or by a root or nested `playwright.config.ts`, `.js`, `.mjs`, `.cjs`, `.mts` or `.cts`.

**go.**
- Reads `go test`'s own output, which hashd already keeps: `go test -json` events as printed, or console output that the toolchain's `go tool test2json` turns into events. The test command needs no change.
- A failing test or subtest is named `<package>#<test>` (`example.com/m/a#TestName/sub`) where the events name the package, with its own output, a panic included. Console output names no package, so its failures cannot be told apart from same-named tests in other packages: they make the facts incomplete, and a baseline never excuses them. A repo whose test command prints console output therefore gets no Go baseline exclusion or go-anyway; one printing `go test -json` does.
- `go test` writes build and vet errors to stderr and names no test for them, so a failed run that wrote anything to stderr makes the facts incomplete. A wrapper that writes its own lines to stderr therefore always reads incomplete.
- A package that failed with no failing test of its own (`TestMain`, a crash outside a test) makes the facts incomplete, as do lines among `go test -json` events that are not events: a wrapper that runs some packages without `-json` or prints its own lines to stdout always reads incomplete.
- `go test` compiles no package without tests, so a baseline exclusion on its failures applies only beside a passing `build_cmd`, as with maven.
- Output with no test events (another tool's run) gives no facts.
- No default side-effect paths.
- Detected by a root or nested `go.mod`, or by `go test`'s `--- FAIL: ` or `ok  <tab>` lines in a command's output.

**pytest.**
- Reads the JUnit XML report the test command's own `--junitxml` (or `--junit-xml`) names, relative to the worktree, through the shared reader. pytest has no default report and no converter for its console output, so a command that names none gives no facts; a named report the run did not write, or one outside the worktree, makes the facts incomplete.
- A failure is named as pytest's node id names it: its file as pytest reports it (from its rootdir), and the rest of the id as its name (`TestA::test_x[1]`), the pair pytest's `FAILED` lines give. An xunit1 report carries the file; for xunit2, the default, it is read back from the classname against the worktree's Python files. A module pytest could not collect is a build failure, with its whole traceback. A failure whose file is in no worktree file makes the facts incomplete.
- No default side-effect paths.
- Detected by `pytest.ini`, a pytest section in `pyproject.toml`, `tox.ini` or `setup.cfg`, or a `conftest.py`, or by pytest's `test session starts` or `short test summary info` lines in a command's output.

**dotnet.**
- Reads the TRX files `dotnet test` writes when the test command asks for them: `--logger trx` under VSTest, `--report-trx` under Microsoft.Testing.Platform. `dotnet test` writes no result file by default, so a command without one gives no facts; the option belongs in the test command configured in hashd, and the project and its CI need no change. Reports are read from `**/TestResults/**/*.trx`, where both runners write them by default (VSTest under each test project, the testing platform under its output directory), and from the TRX files directly in the command's own `--results-directory` when it names one in the worktree; one outside it makes the facts incomplete. A results directory outside `TestResults/` is not cleaned by default, so its earlier runs' files read stale until the repo declares it in `build_side_effects.clean` (beside `**/TestResults/**`, since a declared list replaces the default).
- Go has no established TRX library, so the file is read with `encoding/xml` against Microsoft's published TRX schema (`vstst.xsd`), only the elements named here.
- A test's name is `<assembly>:<class>.<test>`, the test as its result names it, data row included (`Calc.Tests:Calc.Tests.CalcTests.AddsRows(2,2,5)`), so two rows, or two assemblies' same-named tests, stay two. xunit's result names already carry the class; MSTest's and NUnit's do not, and get it from the test definition. The assembly comes from the definition's `codeBase`. A failure keeps its whole message and stack trace.
- `Failed`, `Error`, `Timeout` and `Aborted` are failures; `Passed` and `NotExecuted` (a skipped test, and the outcome MSTest and NUnit write for an inconclusive one) are not. Any other outcome, a run summary that is neither `Completed`, `Passed` nor `Failed`, and a `Failed` summary naming no failing test (a test host that stopped before reporting) make the facts incomplete.
- A test project (a `.csproj`, `.fsproj` or `.vbproj` that sets `IsTestProject`, `IsTestingPlatformApplication`, `EnableMSTestRunner` or `EnableNUnitRunner`, uses `MSTest.Sdk`, or references `Microsoft.NET.Test.Sdk`, `MSTest`, `MSTest.TestFramework`, `xunit.v3`, `xunit.v3.core` or `TUnit`) whose assembly wrote no fresh TRX this run makes the facts incomplete: it may have failed to build before its tests ran, so a run of a subset of the test projects reads incomplete too. Its assembly is its `AssemblyName`, or its file's name. A project marked a test project only through `Directory.Build.props` is not listed, and one whose `AssemblyName` uses MSBuild properties always reads unreported.
- A project without tests that fails to build writes no TRX, so a baseline exclusion on its failures applies only beside a passing `build_cmd`, as with maven.
- Default side-effect paths: `**/TestResults/**` as `clean`, because each run writes a new, timestamped TRX that would otherwise be read as stale by the next run. Cleanup includes gitignored files created by the command and preserves files present before it. The adapter adds no `ignore` defaults: the repository’s `.gitignore` covers .NET build output, while real `bin/` entry points in mixed repositories remain eligible for commits.
- Detected by a root or nested `.sln`, `.slnx`, `.csproj`, `.fsproj`, `.vbproj` or `global.json`, or by VSTest's `!  - Failed: ` summary or the testing platform's `Test run summary: ` line in a command's output.

An adapter:

- reads only structured output the tool already writes, such as report files in a documented format, and never parses free-text console output itself; it may run the tool's own official converter on that tool's output (for example `go tool test2json`);
- contributes facts only: failing tests, default side-effect paths, and detection hints for `project add`. It never changes control flow: it does not stop a run, skip the fix loop, classify a cause or choose a transition;
- reads third-party formats with established libraries and never re-implements them;
- never requires the project to add a plugin, a reporter or a CI change.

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
| `ACPTurnWatcher` | a turn failed upstream although the protocol reply was ordinary, with the provider's status, message and reset time | no evidence beyond the reply |
| `ACPUsageReader` | the turn's `session/prompt` usage normalized into priceable parts with the provider and model it bills under, and deferred `usage_update` wake-up evidence incorporated into the attempt's accounting (`ACPWakeUpUsage`) | unpriced raw totals (`acp_usage_semantics_unqualified`); missing or unqualified wake-up usage records `acp_wakeup_turn_usage_not_captured`, downgrading complete accounting to partial while leaving unavailable accounting unavailable |
| `EndpointReader` | whether the launch's environment sends model calls somewhere other than the native provider, and the billing provider and region when that endpoint states them (Claude on Bedrock) | native endpoint: the reported provider prices the call |
| `RuntimeConfigComposer` | the runtime configuration composed over the one the launch inherits: hashd's MCP servers, and the launch's delivered input directories opened to the harness's own permission layer, as variables and, where the harness reads it only from files, files in a directory of the launch's own | MCP servers through core's injection for the harness; nothing for delivered inputs |

An adapter contributes facts only. Core decides every verdict, retry and transition from them with its own rules: an ACP turn failure, for example, is classified by the same status rules as any other harness's structured error: a spent quota allows at most one immediate retry, and a rate limit or outage is a failed attempt the retry ladder retries after the provider's recorded delay. An adapter reads only the harness's own structured evidence, never agent text, so a time or status the agent merely quotes cannot decide anything.

A stage's selected input files (`RunStageOptions.ReadFiles`) reach its agent as copies, each in a directory of its own under `<TranscriptRoot>/inputs/`, which the prompt names in place of the original (`server/internal/agents/delivery.go`). The stage fence opens those directories read-only and nothing beside them (`opsfence.Fence.ReadDelivered`), and a harness's own permission layer is given the same directories through `RuntimeConfigComposer`, together with the directory holding the project environment's as-file entries and the browser session's capture directory, which the fence also opens read-only, with or without MCP servers, fenced or not, on every attempt and resume: both layers open one selection. Files the adapter returns are written through an `os.Root` into a directory of the launch's own beside the other harnesses' MCP config files and removed with them; the adapter writes no permission rule, so every rule the harness's config sets still holds, a configured denial included. The copies are read-only files: with the fence off that prevents only tool and plain shell writes, and the fence is what prevents `chmod` and deletion. Delivered files outside the checkout are readable in Claude, Codex, OpenCode and Qwen; only OpenCode's adapter needs to compose this. Qwen runs over ACP and asks `session/request_permission` (kind `read`) before reading a path outside the checkout, which hashd's ACP permission answer allows as a read on every shape (checked against Qwen Code 0.27.0). Copilot does not yet receive read access to them: its own permission layer refuses paths outside the checkout, and it has no read-directory flag hashd has verified against an installed binary. A launch whose root holds its conversation's deliveries alone (chat, one root per conversation) passes `RunStageOptions.KeepDelivered`, so the copies its earlier prompts named stay granted, as delivered, on a turn that names none of them again, resumed or the fresh send a failed resume falls back to. OpenCode's composition: docs/AGENT_MANAGEMENT.md, **OpenCode distribution and configuration**.

An ACP declaration's `launch_args` may name one of the launch's own environment variables as `{env:NAME}`, for a runtime that takes a directory as a flag where hashd points it with a variable. An unset or empty variable fails the launch with a Diagnostic rather than running with the placeholder.

In an ACP declaration (`kind: acp`), `tool_allowlist_path`, `instructions_path`, `model_option`, `model_category`, `effort_option`, `effort_category`, `permission_mode` and `resume_method` are optional. A stage's model and effort apply through the slot the declaration names: `model_option` / `effort_option` is a fixed config-option id sent with `session/set_config_option`, and `model_category` / `effort_category` names the ACP config category whose advertised option applies the value — a declaration sets an id or a category for one setting, never both — so after the session is established hashd sends the id of the option the session advertises in that category; each `session/set_config_option` response carries the session's complete configuration state, which hashd re-reads before resolving the next setting, so a model selection that introduces its reasoning option still gets the effort applied. A model whose category the session does not advertise is sent with `session/set_model` (`sessionId`, `modelId`) when the session advertises `models.availableModels`. A declared `permission_mode` is sent with `session/set_config_option` on the session's advertised mode-category option when it has one, else with `session/set_mode`. A configured model or effort with no way to be applied fails the attempt before `session/prompt` (`agents.acp.config`, naming the setting and its value); the prompt is never sent with the setting dropped. When `instructions_path` is omitted or the runtime does not take instructions in its system prompt, instructions lead the prompt as their own text block: on a fresh session the repository's instruction files, on a resumed one only what a resume adds, since the session's history already holds the first prompt's. When `resume_method` is declared (`session/resume` or `session/load`), hashd honours it and verifies the matching `initialize` capability; when it is omitted, resume negotiates `session/resume` if `initialize` advertised `sessionCapabilities.resume`, else `session/load` if it advertised `loadSession`, and otherwise refuses with `agents.acp.resume`. With either method, notifications the agent sends before `session/prompt` (such as resume replay) are gated by `acpTurn.active` and add nothing to the turn's response text, `text_delta` stream events or recorded usage; raw lines still reach `onStdoutLine` undecorated. An ACP declaration's `auth_methods` may be env-only — every entry carries an `env` variable: a launch whose environment sets a declared method's variable calls `authenticate` with that method's id before `session/new`, and such an agent offers no interactive or headless sign-in (no Fleet sign-in action, no `hashd agents login` flow, no per-owner machine-local login home); its credential registers through the existing credential form. The first declared method whose variable is non-empty is the one sent, and a refused `authenticate` fails the turn without trying another, classified as an authentication failure (unless the refusal's own report names another auth kind or a transient fault), so the registered credential's health records it. An env method may carry a `credential` block (`method`, `kind`, `file`, `personal_only`, `settings`, and for the registration form `hint`, `source_file`, `examples` and a file kind's `document` shape: `type_field`, each type's required fields, non-empty strings, and `object_fields`, the required fields that are non-empty objects instead) naming the registered credential method it runs on, validated at registry load; without one, an API key runs on the first `api_key`-role env method. A `file` kind is materialized at 0600 under its `file` name, marked with the registration it holds, in the owner's agent home, beside any kept owner path and never inside it (a run on a replacement registration gets its own file and never changes one a running run holds), its `env` variable set to the absolute path, and removed on the last release of that home; each `settings` key's registered value is set on the `credential_env` variable it names, over any `home_env` clear of that variable.

With no `tool_allowlist_path`, hashd's `session/request_permission` answer enforces the stage shape's read, write and shell capabilities (`read`/`search`, `edit`/`delete` when the shape writes, `execute` when the shape allows inspect or full shell) — the same decision whether or not an allowlist is declared. A permission request counts as an MCP tool call and is allowed regardless of kind only when it names a server supplied for that launch through `_meta.mcp` (server and tool), `_meta.serverId`, or the declared `mcp_tool_name` template; a request naming an unsupplied server, or no server, gets only what its kind allows. An ACP launch of an inspect-shell shape (writes: false, bash: inspect; the reviews) runs under the same policy as every other harness's review: any declared tool allowlist carries the read, finish and shell tools and omits the write tools, hashd's session/request_permission answer allows execute and rejects edit and delete, and the stage fence contains it. agy offers review shapes.

An ACP attempt ends when its protocol turn and any wake-up turns it triggered have settled; the runtime is not kept alive between stages. Deferring finalization past `end_turn` is an opt-in declaration option (`defer_end_turn`, with optional `background_task_pattern` for runtimes whose tool-call reports name a backgrounded task rather than leaving the call open); declarations without it end immediately on `end_turn`. `agy`'s declaration opts in (`defer_end_turn: true`) and supplies the background-task fact verified on `agy 1.5.12` (a backgrounded `run_command` stays `in_progress` across `end_turn` until it exits, so open tool-call tracking detects pending work and waits for the out-of-turn wake-up turns to settle).

Harness-specific code still outside adapters (launch controls, failure classification, usage accounting, credentials, MCP configuration) is to be moved into its harness's declaration or behind its adapter, never extended (AGENTS.md, **Architecture: Agent Harnesses**).

### Process containment

`server/internal/procgroup` contains stage launches by owner: a story or workstream on the server (`procgroup.Owner(project, entity)`, entered in `RunStageWithOptions`), an attempt on a runner (entered at dispatch). Agent launches and, under an owner, the project commands run by commandexec.Run and hooks.RunContext start through procgroup.Start; only a caller that holds the forking thread asks for die-with-parent. Where `ProbeScopes` found user scopes usable, `procgroup.Start` runs each launch in its own transient scope named `hashd-<digest>-<pid>-<n>.scope`, the digest a fixed-length sha256 of the ops root and the owner; otherwise in its own process group. `KillOwner` is the one hard kill: each live launch's process group first, then one `systemctl --user kill` of the owner's scope pattern, plus the owner's cancelled contexts and a refusal of its later launches until `Forget`. Every stop of a runner attempt (cancel, pause, abandonment, a runner access change, the story leaving the runner, or the server no longer authorizing it) runs KillOwner for the attempt's owner before it joins, and a failed kill fails the stop. Every end of a runner attempt also kills its owner: StageWorkspace.Finish kills the owner's processes before Held.Settle without cancelling the finish and result delivery that follow, and the attempt's launch kills them again (`procgroup.KillOwnerProcesses`) once the attempt has returned, which also covers an attempt that ended before its workspace was ready. A process that a build, test or hook command leaves running is killed with the rest when the stage that ran the command ends; a hook cannot start something for a later stage to use. Nothing is kept after a launch exits; scopes run with `--collect`, so none stays loaded. No process start or systemctl call runs under the owners' lock. When a finished stage's `Held.Settle` finds its checkout lock still held, it SIGKILLs the processes holding the lock (read from `/proc/<pid>/fd` and `/proc/<pid>/cmdline` on Linux, `lsof`/`ps` on macOS, excluding the runner's own process), narrates each by scrubbed command line and PID on the workstream -- through the retained-evidence record path when the stage's own context has already ended -- and then takes the lock within the stage's deadline, or, once that deadline has already ended, within the finished stage's retained-evidence budget; a lock still held when that wait ends fails with `runner.workspace_exclusion` naming those holders (or stating that no holder could be identified).

## Connector Planning Inputs

`attachments.Prepare` is the single server boundary for typed references and
`POST /plan/quick.references` selections. Providers return canonical references,
connection/resource identities and per-file SHA-256 from the bytes they wrote.
Selections are expected identities, not permission to substitute a resource.
`story_attachments` links are nonexclusive and unique per story, connector,
connection and resource; prose edits never implicitly remove them.

`story_attachment_captures` binds a complete file manifest to the existing
planning/editing `content_owner` (the owning Temporal execution RunID). Capture
runs before routing/refinement, outside a database transaction; publication checks
the owner again inside `reqs.WithStory`. Every file must match its provider digest
before any link/capture is published. Same-execution retries reuse captured bytes;
a later explicit owned planning/edit execution may acquire a new capture while
old evidence remains. Digests establish byte integrity, not remote authenticity
or freshness. Files live beneath the existing project artifact directory; normal
failures clean unpublished scratch. This adds no retention/garbage-collection job.

`attachments.Link` links one tracker story to a story at rest, outside
planning, as the one leg of the tracker-link workflow
(the tracker is read with the story owner's account for a personal connector and with the project's account for a project connector, `PlanningConnectorHost`):
it resolves and validates the reference as `Prepare` does, then
publishes one link and its capture inside `reqs.WithStory`, refused while a
`content_owner` holds the story or the story already has a live link from that
tracker. `attachments.Unlink` sets `story_attachments.unlinked_at` instead of
deleting, so captures stay as evidence; every reader skips unlinked rows, and a
later link of the same item clears the mark.

Connector reads authenticate by the connector's `ACCOUNT_KIND`. A personal connector is read with a person's own account for the project's configured destination. A project connector is read only with the project's account for the project's configured destination, pinned to it, in solo and team mode, and never through the ordinary host.

A connector's typed item projection (`ResolvedArtifact.projection`) is pinned
with the capture it came with: the server writes it as one more manifest entry,
format `projection`, digested like the files, so no second store holds it and a
connector file can never claim that format.

A connector may also name the repository a change belongs in
(`ItemProjection.target_repo_hint`, mapped from the connector's own field
setting, for Azure `azure.fields.target_repo`). In a multi-repo project every
planning or edit capture records the imported item's value as
`tracker_target_repo` (`pm.ApplyTrackerTargetRepo`), and the value is matched
exactly against `project_repos.name`. A story with no target, none inherited
from its suggestion, takes a primary or active match as its `target_repo` in
that write, and planning then runs no `pm_route`; a target it already has is
never overwritten. Any other value -- a typo, a renamed repo, a `reference` or
`ignore` repo -- is not a target, and the router is never handed it. For a
story with no target, planning stops before
any `pm_route` (`pm.TrackerTargetStop`): the story lands in `draft_failed` with
cause `refused`, its suggestion stays claimed, and it carries the shared
Diagnostic (`pm.UnknownTrackerTargetDiagnostic`) with the `hashd story retry`
step. A retry captures the item again and re-reads the repos, so a corrected
field, or a repo registered or promoted under the name, is taken as an exact
match with no router; a name that still matches nothing stops again. A story run with no target takes an
exact primary or active match as its target and refuses any other name with
the shared Diagnostic (`pm.UnknownTrackerTargetDiagnostic`, 409) before any
workstream is created. A story run with no target and several routable repos
is refused outright, and so is one in a project with no primary or active
repo: a story's repository is chosen when the story is planned, and a run
launches no router. Each run reads the repos' current
status, so a repo registered or promoted under the name is picked up by running
again, but it uses the item's value as last recorded on the story and does not
capture the item again: a corrected item takes effect after `hashd story edit`
re-captures it. Two notices are derived on read: `unknown_target_repo` while
the value names no primary or active repo, which for a story with no target
means it waits for a person to settle the repository, and
`target_repo_disagrees` while the story targets another repo than the
routable one the item names. A single-repo project records nothing: its
stories carry no target.

Complete readable capture content is appended after planning prompt rendering,
so source braces and HTML comments are not template syntax. Binary source files
remain available by local path and authenticated manifest-index read. Story
attachment listing exposes recorded metadata and those full-read URLs, never
server file paths. Full reads verify the committed digest and serve downloads
with `nosniff`; missing or changed evidence is an error, not an empty record.

Implementation delivers the latest capture of every live story attachment into
its run directory, verifies the bytes, and grants those paths to the agent.
Authored prompt text is never scanned or rewritten. No connector cache or live
account is read to assemble an implement prompt.

`refs/refparse` is the single tokenizer. Connector declarations carry
`reference_pattern` (RE2, the argument following `@name:`); built-ins declare
patterns in `BuiltinTypes`. Only complete grammar matches at a word boundary
are references. Backslash-escaped at-signs and Markdown code are literal.
Planning and chat aggregate unresolved items in a Diagnostic before calling an
agent. A planner run (first draft, planning retry or edit) resolves references
in the story title, the discovery suggestion context, the story input it is
handed, and the parts of its instruction a person wrote or whose author was not
recorded, chosen by one rule (`pm.PlanningReferenceText`) from the parts'
recorded authorship; hashd's own question text rendered from clarification
rows, the server's framing of the instruction, the story's stored open
questions and the preserved feedback of failed edits are not resolved.
Per-artifact Diagnostics preserve provider reasons and repair advice;
string-only errors get no inferred cause. A failed refresh can use only the
same story's verified stored capture, with a notice explaining the failure.
Planning records this as a refusal rather than a crash and preserves unapplied
edit feedback for retry. Jira issue fetches,
GitHub issue fetches and Figma frame imports produce capture evidence. Figma
identity belongs to each imported resource generation, not the manifest's latest
configured file. Legacy caches without producer evidence remain readable through
their existing paths but cannot be promoted into a trusted planning capture;
an explicit refresh/import is required. Cache listings are not remote resources.
New Story/New Bug in TUI and Web share this submission path: picker selections
add expected `ResourceReference` identities to the private draft; only ordinary
quick-create submits them. Browse, preview and cancel create no story or link.
A selected source attaches even when its literal is edited/deleted; prose references
remain independent. Each client keeps only its own insertion range and exact buffer
snapshot. Remove undoes that insertion when unchanged, restoring any original text;
no matching-token search/deletion occurs. Ambiguous edits retain selection and its
expected identity unless the operator explicitly chooses “Unselect, keep text.”
Cancel preserves both. Duplicate Add neither duplicates selection nor inserts text.
Optional `REFERENCE_ACTION` / `SEARCH_REFERENCES` declarations feed the existing
host capability and `search_references` verb. Jira text searches use configured
project scope, or explicit nonempty site-wide queries when no project is set;
exact supported issue references may name other projects. Native Cloud/DC pages
are consumed one at a time; missing continuation evidence is an error.
Declared `ReferenceAction.filters` (key/label/multiple) feed the same generic
controls in both clients. The host validates the complete typed filter map before
calling a provider; callbacks without filters retain their three-argument call.
Nonempty filters permit filter-only search, never blank enumeration; a
watch's read (`watch_scope` on the request) is not a picker's search, and reaches
the provider with its filters as given, none included, for the provider to list
or refuse. It reads only at the `REMOTE_SCOPE` it names: the host refuses it,
before searching, when the connector, as that search loads its configuration,
points elsewhere. Jira exact
keys remain key constraints when filters are supplied. Labels are ANDed; status
is provider-native, and updated-since uses the timezone named in the field label.
GitHub searches the configured/detected repository through the existing gh
transport; detected URLs retain the host. Query/filter/source changes invalidate
native-page cursors and stale UI reads while preserving selections and independent
file downloads. `incomplete_reason` displays provider partial-result/ceiling
notices separately from `next_cursor`; there is no all-pages crawl or Hashd cap.
Unsupported literal syntax fails explicitly without changing the draft.

A connector declares itself a story source with `ReferenceAction.intake`
(`default_filters`: declared keys and values an import picker opens with). It
is part of the declared shape, returned whether or not the connector is
configured; availability stays `available`/`reason`. The host marks an action
unavailable when a default names an undeclared filter, gives a single-value
filter several values or is blank. GitHub (`status: open`), Jira
(`status_category: To Do, In Progress`, i.e. `statusCategory in (...)`, in the
configured project or site-wide), Azure Boards (`state_category: Proposed,
InProgress, Resolved`) and ClickUp (no default: browsing the List lists open
tasks) are story sources; Confluence and Figma have no reference search and are
not. An import source is a story source that is available: the Web and TUI
import pickers offer only those and preselect the only one, show a single
"More connectors available" line pointing to Connectors settings (never naming
unconfigured connectors or their reasons) when another story source is not set
up, and the Web Plan menu's import row withholds Import while none is available,
stating so with the same pointer, as does the TUI's `i`, whose Quick Actions
show a tip to connect a tracker instead. Azure has no text-free
search, so an empty query lists through WIQL: each
work item type's states and categories are read (`workitemtypes/{type}/states`,
the lifecycle's source), the query pairs each type with its own states -- a
category belongs to a (type, state), not a state name -- pages by id
(`[System.Id] > last`, `$top` one past a page) and batch-reads titles; a state
whose category is unrecognised is excluded and reported. With text alone, a
category filter is applied to each search page by the same pairing; with a
structural filter (area or iteration path, tags, `changed_since`, a team and its
current iteration) text joins the same WIQL as `CONTAINS WORDS` on title and
description. The project's `azure.intake` settings are the picker's defaults
(prefilled, editable; open categories when unset), and a malformed one makes the
action unavailable with its reason. A `saved_query` runs a stored flat query as
stored, paged over its sorted id list with the cursor bound to that list; tree
and one-hop queries and a result at Azure's WIQL limit are refused.
`azure.intake.sources` lists several projects of the one organization: one
organization WIQL ORs each (project AND its filters), items carry their
`source` label on `ResourceReference` (display only, not identity), and a source
that cannot be read is left out and named in `incomplete_reason`.

`GET /connectors/search` adds page-local `imports` marks, from the Hashd server
(`reqs.LookupLiveImports`: one query over the project's stories that carry an
import, one over each connection's suggestions), for the returned items already
imported in the project; connectors' own search knows nothing of suggestions,
and only the import picker acts on the marks. Each mark names its item by
connector, `connection_id` and `resource_id`. `POST /suggestions/import/marks`
returns the same marks for any batch of items, across sources, calling no
tracker and writing nothing; the Web picker uses it to recheck a selection that
spans pages and sources on each live refresh. An unreadable lookup is reported
as `imports_unavailable`, never as nothing imported. `POST /suggestions/import` checks
each item against the capabilities probe -- story source, available,
`connection_id` equal to the connector's current `REMOTE_SCOPE` -- before its
write transaction, which calls no tracker, then creates or refuses per item.
Typed `refs` (as `hashd story link` takes them) are resolved first with the
caller's account through the story-link tracker selection and resolver; a ref
the tracker cannot read, or reads only part of, is a refused outcome, and a
tracker-selection failure refuses the whole request.
An open or dismissed suggestion keeps its connector, connection and resource
identity imported within its project. Dismissal therefore still blocks another
import: both the refusal and advisory marks name the dismissed S-id and explain
`hashd plan restore S-<id>`. Restoration makes that same suggestion available
and continues to block duplicates. A surviving story remains the stronger import
record and takes precedence in the refusal and marks. Neither dismissal nor
restoration writes to the tracker; another project or connection is independent.

`GET /connectors/search`, `POST /connectors/preview` and
`POST /connectors/preview/files/{index}` are authenticated operator reads, excluded
from internal-agent token scope. Preview shares capture identity and file integrity
validation, returns all readable text plus file descriptors, and never exposes a
cache path. Full download re-resolves the selected identity and requires both
provider evidence and the preview's expected digest; changed content requires a
new preview. Returned bytes are the verified bytes, not a later cache read. Active
content is escaped text or an octet-stream attachment with `nosniff`. There is no
preview store/session or shared response cache. Preview does not pin submission:
planning's fresh owned capture remains authoritative. TUI file saving explicitly
creates a new client-local file and refuses existing files/symlinks.

Other editors keep text-only autocomplete. Outbound synchronization remains separate.

### Tracker watches

A tracker watch keeps one person's own not-done work in one tracker
flowing into hashd as that person's stories, each linked to its item. A
watch that is on acts through its scan. Each housekeeping sweep of the
project starts one scan of every watch that is on, for every owner
(`EnsureConnectorWatchScans`, beside the PR watch backstop), and waits for
none; there is no timer, schedule or setting of its own. The scan is the
`connectorwatchscan:{project}:{connector}:{owner id, 0 for unowned}`
workflow (`DispatchConnectorWatchScan`), started with
`WorkflowExecutionErrorWhenAlreadyStarted`, so a scan still running when
the next sweep comes is not started twice and is not a sweep error. It reads
the watch with `ReadConnectorWatch` as it stands -- the filter in force, the
owner's own account, every page -- and pulls in each item that read's skip
rule (`classifyWatchItems`) marks `create` as the owner's story, linked to
the item by its reference exactly as `hashd story link <story> <ref>` links
one: nothing is written to the tracker, and find-or-create is never used.
Each pull-in re-checks the project-wide live-link and live-import rule in
the transaction that creates the story (`PullInScannedWatchItem`), so an
item linked or imported since the read, or by a concurrent or retried scan,
gets no second story. Once its tracker read succeeds the scan replaces the
watch's last-scan record (`scanned_at`, `scan_stories`), and it adds each
story it creates, with the item it came from, in the write that creates the
story; a scan refused before or during its read leaves the previous record.
Each item whose leg ends in error, once its re-runs are over, is added with
its own Diagnostic to `scan_failures`, once per reference
(`RecordScannedWatchItemFailure`), so the record names every failed item
where the workflow's own failure names only the first few. The final step
records a failed scan as a durable `operation_result` and alerts its owner.
The next scan that ends without failure clears it; a watch found off does
neither. Success is published only after a previous failure.
`GET /connectors/{name}/watch` serves that record's stories as `last_scan` and a scan
in flight as `scan_running`, read from the workflow, never stored. A watch belongs to one person, for one
connector in one project (`connector_watches`, one row per owner; single-user
mode's implicit user is `user_id` NULL, as connector accounts store it). Every
watch route reads and writes only the requester's own row, the requester
resolved as for the personal accounts the watch reads with (`watchOwner`, by
`personalOwner`), the same code path in solo and team mode: no request names
another person's watch, so each person sees and changes only their own. In
team mode that is only ever the signed-in user; an unowned server token,
which `ResolveActingUserID` would resolve to the server's owner, is refused
before anything is read or saved. Whose watch it is needs no account store:
while that store is unavailable, the owner still reads their watch, its
account reported unavailable, and still stops it.

A watch reads its tracker only with its owner's own account for the
connector's configured destination: every host call, capabilities included,
goes through `callerReadHost` with the owner's identity (`connectorWatchHost`).
Nothing falls back to the asker's account, the project's configured
credentials or the host's; an owner with no usable account is refused, the
refusal worded for the owner.

Its filter takes one of two forms: the connector's declared filters
(`ReferenceAction.filters`, key to values), or one query in the connector's
native query language, sent as written. A connector that declares
`NATIVE_QUERY` takes a native query, and labels it with that declaration. One
that declares `WATCH_DEFAULT` -- the filter of a person's own not-done work, in
its declared filter keys, `me` meaning the reading account's own user -- may be
watched with that default instead (`default`). The default is resolved per
project, so only the project-scoped capabilities read through the owner's
account reports it. A default request is read, saved and recorded as the
declared filters the default stands for at that moment, its tokens (`me`,
`current`) kept for the connector to resolve with the reading account, so a
default that changes later changes neither a saved watch nor a recorded
preview. Declared filters are kept as their search takes them: blank values,
and the keys they leave with none, are dropped, by the connector host's own
rule, once the host's own checks pass on the values as given. A filter mixing
forms, a native query given empty, an undeclared key, several values, blank
ones counted, for a filter that takes one, and a native query or default the
connector does not declare are refused before anything is read, and so is
every read of a connector whose `WATCH_DEFAULT` the host refused
(`watch_default_problem`); the values themselves are the connector's own
`search_references` to check, as the import picker's are.

`ReadConnectorWatch` is the one read and skip rule. The preview shows what it
returns, and the scan that acts on a watch must call it rather than repeat it,
so the two make the same tracker call and classify alike. It reads every page,
with no item cap; an `incomplete_reason`, a cursor already returned or any
failure fails the whole read, and no partial list is returned. Each item, in
the tracker's order, is `create`, or `skip` with the first reason that applies:
the import refuses its identity, it repeats an earlier item, a story links it
or it is imported (`reqs.LookupLiveImports`, counting live links), or the
import's gate refuses it (`storySourceGate.refusal`). The read writes nothing.

`POST /connectors/{name}/watch/preview` is a synchronous read like
`GET /connectors/search`. Only a successful preview is stored, with the watch:
the filter it ran with, where it read (the connector's `REMOTE_SCOPE`, which
its items were classified against and every page's search confirmed, under
that search's own configuration, as `watch_scope`), when it ran, and every item
with its outcome and reason. A configuration that moves the connector during
the read fails it. A first preview creates the watch off; a failed one leaves
the stored preview as it was.

`GET /connectors/{name}/watch` is the single source every client renders, so
no client works any of it out: on or off; the owner; the owner's account for
the connector's destination, or that they have none (`connectorStatus`); the
filter or native query in force, which with none saved is the declared
filters the `WATCH_DEFAULT` stands for where one is declared, and otherwise no
filter; the
`NATIVE_QUERY` label; the watch default; the stored last preview, or `null`
when none has run; and the warnings. When the connector cannot be read
through the owner's account, the read carries the refusal a preview would
meet and leaves out what only that read says: the watch default, and the
filter in force when none is saved.

`PUT /connectors/{name}/watch` sets on or off and, when it names one, the
filter. Every save as on -- turning a watch on, changing its filter while it
is on, or saving it on again -- is refused (409) unless the stored last
successful preview ran with exactly the filter being saved, compared by
canonical encoding, and read where the connector points now; the refusal's
help names
`hashd connector <tracker> watch preview` with the request's own flags, so it
previews what the same request saves when made again, or, for an empty set of
filters, which no flag names, describes that preview instead. The watch is
read, the rule decided on it and the result written in one transaction that
takes the write lock at BEGIN, so no save or preview lands between the read
and the write. A save as on also holds the project lifecycle lock, which
configuration writes take, from reading where the connector points through
that write, so no configuration write moves the destination it was compared
with before it lands. Stopping a watch that exists needs no preview and meets no
refusal, so an owner who can no longer read the tracker can still stop it.
Anything else -- turning a watch on, saving a filter, or making the watch, even
off -- first meets the preview's own story-source and filter-form refusals.
Declared filters named while the watch is off need no preview, so their
values get the connector's own check instead (`checkWatchFilters`): before the
transaction, the save reads one page of the connector's search with them,
through the owner's account, and keeps nothing it returns; the connector's
refusal comes back whole, and nothing is stored. A
watch turned on with no filter saved saves the one in force, so a watch that
is on always reads with a filter it saved. A refusal stores nothing. While a
watch is on, every save and read warns that its intake has no dependency
graph, so planning is best effort and will not sequence the stories it pulls
in; and, when the stored preview ran with the filter in force and would create
more than 20 stories, how many. Warnings never block a save. Saving starts no
scan, workflow or timer and creates no story, suggestion or link; neither
saving nor previewing adds an event-bus type or an `events` row.

## Suggestion Lifecycle

The existing `POST /suggestions/{id}/transition` path accepts `dismiss`
(`available` → `dismissed`) and `restore` (`dismissed` → `available`), with an
optional complete `reason`. Dismissal can omit `trigger`; restoration requires
`trigger: "restore"`. Dismissed suggestions are not actionable and do not
satisfy suggestion dependencies as completed work. Restoring re-evaluates the
original dependencies and active-story coverage. A wait on a story is judged by
the story prerequisite rule (`fsm.StoryPrerequisite`), so a wait on an
abandoned story is no wait, while an `S-<id>` wait's source story must be
implemented or closed.

`reqs.TransitionSuggestionWithData` commits the state, current dismissal and
`suggestion_changed` event in one transaction, publishing only after commit.
The server resolves the actor through `resolveActingUserID`: authenticated
request identity first, otherwise the solo server owner, otherwise explicitly
unattributed. The suggestion's creator attribution stays unchanged. Current
metadata is `suggestions.data.dismissal`, containing `actor` (account ID or
null), `timestamp` (UTC), and optional `reason` (including an explicitly empty
reason). The same clock value is used for event `created_at`, event data and
the published timestamp. Event data records `suggestion_id`, `trigger`,
`from_state`, `status`, `actor`, `timestamp` and optional `reason`; `events.actor`
also records the resolved account ID when present.

Restoration removes only the current `dismissal` object and updates status;
all other fields and links, including large numeric JSON values, survive.
Earlier dismissal events remain available after restoration and subsequent
dismissals. Event-write or commit failure rolls back the whole decision.
Invalid or repeated dismiss/restore actions return a conflict Diagnostic
naming the suggestion and its current state. These actions cannot carry story
link or planning-field changes. Claim, completion and revert retain their
existing retry semantics. Claim and dismissal contend on the same suggestion
state, so only one succeeds. The `dismissed` presentation status uses the
existing `neutral` role in the shared tone contract.

## Restart Holds And Action Availability

A restart hold (WF.md "Restart holds") refuses execution-changing verbs
server-wide while it stands, independent of `available_actions`: the FSM still
advertises what the state allows, and the request is refused with a 409
Diagnostic sourced `hold.restart` naming the hold and the command to retry.
Refused while a hold stands: run (including Go), approve, reject, answer (story,
workstream, final clarification), plan new/quick/claim/retry/discover and story
split, replan, reset, close, workstream remove/delete, project remove, story run
and cancel, docs, merge and AI resolve, add-commit, PR create and push, detect,
and artifact-lock acquire, cancel and override. Heartbeat and release of a held
artifact lock stay available. Read endpoints are never refused.

The owners: route-level admission in each handler before its first side
effect, taken inside the project lifecycle lock; the engine chokes
`dispatchWork`, `signalHumanGateTemporal`, `closeRunExecution` and
`cancelDispatchedWork` for worker-originated and startup paths
(`server/internal/api/restart_hold.go`). The hold store is
`server/internal/holds`; the workflow boundary is
`server/internal/temporal/workflows/hold_boundary.go`; the stop gate is
`server/internal/cli/restart_wait.go`.

### The hold: storage, admission, boundary check, readiness and release

What a restart hold refuses and where each workflow family stops for it are in WF.md, "Restart holds". How it is done:

**The hold.** One row per owner kind and scope on the system database (`execution_holds`, `server/internal/holds`). A restart hold is server-wide -- it names no project or workstream, and covers every project and every workflow family in `server/internal/inflight/families.go`; a **workstream pause** names one workstream and covers only its marked stop points (see below). The row carries the exact request that holds it (`request_id`: chosen by the requesting command for a restart hold, the claim token of the execution asked for a pause) and the server boot that took it (`boot_id`). `POST /restart-hold` takes or re-asserts it; `DELETE /restart-hold?request_id=` releases it; `GET /restart-hold` reads it and the startup release below. These routes accept solo-mode callers, team-mode owners and admins, and the host credential: the token the running server writes to its ops directory, readable only by the account that runs it, which this host's stop-gate requests carry when hashd holds no stored sign-in, and which the middleware confines to the stop gate's routes (these, `GET /inflight` and `GET /health`), refusing it elsewhere with `auth.host_scope`. The internal service token never reaches them.

The refusal is race-free by one admission lock, shared by both hold kinds. Every admitted request holds its read side until its engine call has returned, and taking the hold takes the write side: when `POST /restart-hold` returns, every request that passed admission has already started (and is described exactly by the inventory), and every later one is refused. Admission is always taken inside the project lifecycle lock, never around it.

At a boundary the workflow runs `HoldBoundaryCheck`, an activity that reads the committed hold rows without the admission lock: an admitted request can be waiting for this very workflow to close, and a hold writer queued behind that request would otherwise block the check. With no hold, it deletes this run's acknowledgement and the workflow proceeds. With a hold, it records an acknowledgement for this exact run (`execution_hold_acks`: workflow ID, run ID, parent execution, entity, boundary), then reads the holds again, so a release that took its acknowledgement snapshot just before this one landed cannot strand the run; if the hold is gone by then, the acknowledgement is deleted and the workflow proceeds. Otherwise the workflow blocks on the `execution-hold-released` signal or cancellation, then checks again. A signal is a prompt to look, never permission: a stray or duplicate one under a standing hold costs one re-check. A run already parked at a human gate reaches no boundary on its own, so it checks only when the `execution-hold-requested` signal arrives; each request is its own numbered site, and the gate channel is not read while it is held. An unreadable check retries under the activity retry policy rather than proceeding past a hold it could not read. Each call site is its own `GetVersion` change, so a run started by an earlier build replays the boundaries it already passed unchanged and holds at every one it reaches after.

**Readiness.** The stop gate decides readiness on every poll from two reads, `GET /inflight` and `GET /restart-hold`. The inventory has four legs: each project's entity scan (the state test in `server/internal/inflight`), each project's visibility listing of the families in `families.go`, one server-wide listing of the counted families keyed to no project (a person's forge sign-in, each open execution its own running line), and the detect start records below. The rows for one entity fold into one line that carries every open execution the listing named. A row reads held -- `held_at` names its boundary -- only when every execution behind it has an acknowledgement matching that execution's exact workflow ID and run ID; a row with no execution behind it (the entity scan alone) never reads held, and every row that is not held is running. One entity row leaves the board instead: a workstream at `implementing` whose runtime_status is not `running`, with no live agent invocation and no open execution the listing attributes to it, whose `run:{project}:{workstream}` an exact engine read reports closed. NotFound is not closure; that row stays. A dead merge leaves too, with its `merge:` and `mergelock:` lines: a workstream at `merging` with a stage failure recorded on its current merging substage, no pending activity on its merge run or on the lock run held for that run, and no other open execution the listing attributes to it. There is no other classifier: nothing is inferred from a stage name, an age or an entity's other executions, and the acknowledging run is not described -- the matched acknowledgement is the evidence that it is parked. The stop goes ahead when this request's hold is still the one in force, nothing on the board is running, and nothing is unchecked. The inventory is all-or-error: when any read behind it fails -- a project database, a listing, the hold or acknowledgement tables, the human-stop reads, the detect records or a detect describe, a run-closure read, a dead-merge read, or the request budget -- `/inflight` answers 503 `inflight.incomplete` with no board, and the gate reports readiness unknown, stops nothing and keeps waiting. While no hold is in force the inventory also lists acknowledged runs still waiting for their release (`release_pending`); readiness does not read it. Work already stopped for a human -- a workstream awaiting review, holding final-review concerns, with merge conflicts or failed merge tests, or whose latest run is blocked, a workstream whose dead merge left the board (its line names `hashd merge <ws> --abort`), and a story with clarification questions to answer -- is listed separately when it is not already on the board, never blocks, and is never touched: finishing or cancelling a restart approves, answers or releases none of it.

**Detect starts.** A detect workflow ID hashes a repo path nothing else records, and the project may not be registered, so a detect start is recorded on the system database (`detect_dispatches`) before it is attempted and settled after, per attempt: a confirmed start binds its run; AlreadyStarted binds the run it names, and leaves the start pending when it names none; an explicit engine refusal, or a start never attempted, clears that attempt's pending mark; anything else (a transport error, a timeout) leaves it pending. An earlier attempt settling late never clears a later attempt's pending mark. The inventory reads these records for every project. A pending start is listed as unchecked, whatever run the record also names -- a closed earlier run says nothing about the start after it -- so a plain restart does not reach readiness over it. A confirmed run is described by its exact workflow and run ID and is on the board while it runs; closed, or not found, it is not.

**Workflow epoch.** A release that cannot replay the histories an earlier one wrote raises the workflow epoch, and its upgrade's runtime migration M024 moves the older store aside (CONTAINER.md, Upgrades). The move loses every workflow open in the store except those the server re-creates from its own databases: a run parked at a human gate (its workstream at `awaiting_human_review`, no decision being delivered, no cycle open), whose approve or reject continues through orphan recovery; PR watches, which housekeeping starts again; and the housekeeping sweep. Everything else blocks it, and so does a runner assignment that is offered, started, or holding a result its run has not taken. The full restart asks once its gate is satisfied, while the server it is replacing still runs: with any blocker it releases its hold, stops nothing, and names each one with how to finish it. On the box that hosts the server, `--force`, and `hashd restart server`, which leaves the sidecar running, are refused before the gate while the move is pending. M024 asks again with the sidecar stopped and refuses, writing nothing, if anything has appeared since; only the release that started that work can run it then.

**Release.** `DELETE /restart-hold` deletes the row only for the request named (a late release from a cancelled request cannot delete a later request's hold, and is refused), then signals every acknowledged run -- by exact workflow and run ID -- while no hold row remains. A delivered signal leaves the acknowledgement for the run's own re-check to clear; a run the engine reports closed has its acknowledgement removed; a signal that cannot be delivered is reported as undelivered and the release is unconfirmed. Release is repeatable: the acknowledgements, not the row, decide what is signalled, so a later release -- any `hashd restart` cancel, or the next startup -- re-delivers. For a workstream, Go (`hashd run`, the TUI and web run action) on a run still waiting with no hold left delivers the release to that exact run and dispatches nothing. A planning, edit or AC-amendment section waiting at its acquisition has no such verb; its release is re-delivered by the next successful restart or start.

**Shutdown, startup, release.** The hold row survives the stop. A replacement server does not start held work before it is ready: held runs are waiting on a signal, hold rows still refuse admission, and startup auto-resume runs only after the startup release. Once the boot is ready -- temporal client connected, worker started, and its own API answering the boot self-dial -- it releases restart holds taken by earlier boots (never the current boot's), re-delivers to acknowledged runs, and records the outcome for `GET /restart-hold`. `hashd start` and `hashd restart` both wait for that recorded startup release outcome and report it, ending early if the server process exits before reporting or refuses the read for want of credentials (a team server started before supervisor credentials exist). A boot that is not ready keeps the holds and says why; there is no retry loop and no failed-start repair. Without the server's user service (`hashd service install`) there is no supervisor; with it installed, the service is the supervisor that starts the whole stack again when hashd-server or the sidecar exits on its own, and `hashd start`, `hashd stop` and `hashd restart` act through it. Work keeps its FSM and micro-commit/section position; nothing completed is repeated to resume. Before its worker starts, the replacement also removes from each project repository the one-off planning checkouts an older server left registered; the kept planning views (docs/CODE_TOOLS.md) stay, and the next planning call cleans and reuses them.

**The commands.** Plain `hashd restart`, `hashd restart server` and `hashd stop`, with or without `--yes`, take the restart run lock first (a concurrent stop is refused), put the hold in force, and wait. `hashd start` and `hashd backup restore` take the same lock, so no start launches a server under a restore that is still publishing; `hashd start --foreground` takes it for its startup unless the `hashd start` or `hashd restart` that started the service, which already holds it, handed the start off. `--yes` answers the command's other prompts and never forces; the wait says so once. Progress prints the whole time: each affected flow with its stage, running time and its substage's existing deadline where the server resolves one ("no known deadline" otherwise), what is held, what waits on a human, and elapsed time -- in place on a terminal, and without one as a line per change plus a full summary every 60 seconds. Every status names Ctrl-C and `<invocation> --force`. A server that stops answering is reported with how long, with readiness unknown and nothing stopped, and the wait continues. Ctrl-C releases this request's hold, stops nothing, and reports whether the release was confirmed. A hold that cannot be put in force (no answering local server, a configured URL on another machine, a refusal) exits non-zero at once with nothing stopped, naming the same command and the `--force` form. `--force` skips the wait: it takes the hold when it can, shows the full inventory (unknown coverage included, no count cap), asks y/n on a terminal (no releases the hold and stops nothing), refuses without a terminal unless `--yes` is given, and proceeds without asking when the inventory is complete and empty; it reports each interrupted item as interrupted, not held. `--force` is refused on `hashd restart telegram` and `web`. Which machine the command acts on -- whether this machine owns the configured hashd-server -- is decided once, before the wait, and the full restart acts on that decision after it rather than resolving the endpoint again. When this machine's running hashd-server listens at a different address from the configured URL -- a rebind, such as `hashd server set https://<lan-ip>:1337` followed by a restart -- the version read, the hold and the inventory go to the running server, the restart prints one line naming both addresses, and the replacement binds the configured address, where its readiness check and startup-release report find it. The running address is read from the pidfile process's own `--listen` argument; when it cannot be read, the gate targets the configured URL as before. `hashd stop` leaves the hold in force; the next successful start releases it. A stop path whose hashd-server stop fails releases the hold it put in force instead and still fails: the server is still up, and no start is coming to release it. The installers run the plain form and stream its progress.

**Sidecar log level.** The Temporal sidecar logs at `warn` to `temporald.log`. `HASHD_TEMPORAL_LOG_LEVEL` in the environment of the full `hashd restart` sets another level for the sidecar it starts (`hashd start` applies it only when no sidecar is running, since it reuses a live one, and `hashd restart server` leaves the sidecar alone, except under the server's user service, where it restarts the whole service, the sidecar included; the level reaches the sidecar the service starts) -- `debug`, `info`, `warn`, `error`, `dpanic`, `panic` or `fatal`, in any case -- because `hashd internal temporald` regenerates the sidecar's config on every start and reads the level then; editing the generated config does not survive a restart. The level lasts until the next restart without the variable. Any other value refuses the start before the sidecar is spawned, naming the variable and the levels, rather than letting temporal-server fall back to a default of its own. `debug` writes far more to `temporald.log`, so it is for a bounded window of investigation.

**Discrepancies recorded by this contract.**

- Families other than detect are found through the per-project visibility listing, so the board is only as current as that listing: an execution it does not return is not on the board.
- A detect start whose outcome is unknown (never confirmed or refused, or an AlreadyStarted naming no run) stays unchecked -- plain restart waits on it -- until a later detect for that repository settles it, or the operator uses `--force`.
- An entity row the listing finds no open execution for can never read held. Apart from the verified-closed `implementing` row under Readiness, it keeps a plain restart waiting until its state changes -- so does an `implementing` row whose run the engine answers NotFound for -- and the way out is Ctrl-C or `--force`.
- A plain-cancelled run releases its own runner claim and stamp once its agent stage stops (version `agent-stage-waits-for-cancel`). A forced cancel, a cancel that reaches the cycle between stages or at a stage that does not wait for its cancellation, and a cancel on a history before that version still leave them for the housekeeping sweep. Because a cancel can still leave them, remove is refused under a hold rather than allowed to close a held run.
- Families with no modeled interior boundary are ready only when closed, however long they wait. A PR-mode merge polling an open PR, and a document lease a person holds (`reqs-lock:`, `spec-lock:`), keep a plain restart waiting until they close; the operator's way out is Ctrl-C or `--force`.
- Restart holds add no bound: the boundary check reuses the runner's quick activity leg, a release signal reuses `dispatch_rpc`, and the command's requests reuse the in-flight inventory's own per-attempt bound. No row is added to the Deadline inventory below.
- A reservation has no expiry and no lease: it stands until its holder or an administrator releases it. A server restart does not end it, and the startup release deletes restart holds only.
- A reservation on a workstream whose only open execution is in a family with no interior boundary -- a PR-mode merge, a push -- reaches `ready` only when that execution closes, the same way a restart waits on it.
- The families whose workflow ID carries a segment a reader cannot supply (`acamend-apply`, `acamend-derive`, `recovery-answer`, `run-cycle`) are found through the visibility index alone, so a reservation taken in the moment between one of them starting and the index carrying it can read `ready` over it. `run-cycle` is covered by its parent -- a run executing a cycle is not at a boundary, so it has no acknowledgement and the described run keeps the reservation waiting -- and admission refuses the answers that start the other three, so the window is a start already in flight when the reservation lands. Closing it needs a durable record of the dispatch, as detect starts have; the restart board reads these families the same way.

### Placement moves, pauses, runner waits and runner slots

A story without a workstream uses the same placement endpoint and story placement CAS,
with no departure or teardown. Started-story placement moves (`POST /stories/{id}/runner`) take the
shared decision path under both locks: restart holds, saved human edits and
open worktree resets refuse. Ownership, destination eligibility, discard
confirmation, expected placement and the transactional
command-occurrence/live-attempt boundary checks remain the move's. An
acknowledged parked workflow is not an open stage.

A pause request is addressed to the execution holding the workstream: its
`request_id` is that execution's claim token. `coveringHolds` honours it only
for a check from the claim's workflow (or a cycle whose parent it is) while
the token is still the workstream's claim, so a request whose execution ended
stops nothing; a gate decision takes a fresh claim. The reads show it only
then, and only while the story reads `running` or `waiting`, since an ended
execution can leave its claim on the row. The token stays off the event
frames and headlines. The next pause replaces it,
settled as ended by `end`.

With no hold row left, Go (`POST /workstreams/{id}/run`) on a workstream whose
run still waits at a hold boundary delivers the release to that exact run and
dispatches nothing.

A pause is a request: at an edge the implementing step table marks `park`
(the mark names the step the next run enters at; WF.md "Stopping at a seam"
lists them), past the `pause-stops-at-seam` version
decision at that edge, the boundary check answers `Stop` for the request
(`stopAtPause` in `server/internal/api/seam_stop.go`), with nothing
acknowledged and no slot given back there. The run stops: the cycle writes its
result as `stopped` with the micro-commit and next step (`runflow.SeamStop` in
the run's result), the request, now honoured, is settled -- removed
(`Server.SettlePause`, released with ended by `stop`) -- and the run records its
closing `run_complete` (`stopped`) and releases its claim and slot through the
ordinary finish. The story is then stopped and waits for a person. Go is the
ordinary dispatch: `seamStopFor` reads the stop while the workstream's command
generation, placement and the commit's undone state are unchanged, and the
first cycle, when select picks that micro-commit, takes the authored entry edge
from `clarification_check` (`resume_stop_*`) and starts at the recorded step on
the checkout as it is: past implement it skips the implementer, and at
implement it hands it the stopped cycle's last review. `coveringHolds` adds
the request only to a check marked `StopAtPause` from its own execution;
joined, unmarked and old-protocol checks are not covered. The PR watch has nothing to stop: a
workstream pause neither covers its checks nor waits on it; the restart hold
still covers it.

### Runner waits and runner slots

What a person sees is in WF.md, "Restart holds". The rules:

**The wait for a runner.** After any boot, upgrade or not, a run whose family puts work on its workstream's runner (`UsesRunner` in `server/internal/inflight/families.go`: run, run cycle, story rebase, PR reopen, and the merge, resolve, PR create and push, recovery answer, add-commit, adjudicate and docs workflows) is held at its boundary until that runner is back: until its event stream (`GET /runner/events`, the connection offers travel on) attaches while its last check-in reported the server's version. That is the earliest point an offer can reach it; an offer made before would be lost when the runner was found disconnected. The boundary check adds this wait to the holds it reads (owner `runner_return`, reason "waiting for runner <name> to come back"), the startup release reports such a run as held with that reason rather than signalling it, and the runner's return releases every acknowledged run no other hold or absent runner covers. Runs on runners already back resume at the startup release, runs that need no runner (a PR watch, a planner section) are never held for one, and the local runner returns the same way. There is no deadline: a runner that stays away keeps its runs waiting, shown as runtime status `waiting`, never failed, and they resume when it reconnects on a compatible version; no other runner's runs wait for it. Moving the story to another runner (`hashd story runner set`) asks its waiting runs to check again, so a move to a runner that is back resumes them unless another hold still covers them. A story at `rebasing` is not moved (`placement.rebase_unpublished`, see **Rebase**), so a story rebase waiting for its runner waits for that runner. The destination rebuilds from the branch, and the placement epoch fences old-runner work; checkout state is never transported. Go (`hashd run`) does not resume a run waiting for its runner, since its own check would hold it again: the `run` row is withheld naming the wait, the route refuses with a 409 sourced `dispatch.run.waiting_for_runner` and dispatches nothing, and the inflight board leaves the run out of `release_pending` (it is held, not missed by a release). `hashd restart` and `hashd start` report each such run as staying held with its reason, resuming when the runner reconnects. The set of runners back lives in the server's memory, so every boot starts it empty.

**The wait for a runner slot.** A runner's capacity (`runners.capacity.<runner-id>`, a whole number of at least 1, 4 when unset) limits ordinary work across every project placed on it: ordinary work is admitted only while the runner's active load is below its capacity. The holder of a project's merge lock (a merge or archive granted the project's merge chute) is the exception: once granted the lock, it is admitted to its runner at once whatever the runner's load, in addition to it, and counts in that load until it gives its slot back, which it does as today -- a merge keeps its place on the runner after it releases the merge lock and gives it back when it queues for the lock again for its archive. The project merge lock serializes every merge and archive of the project, so a holder waiting for a slot keeps the lock idle while merges on runners with free slots wait behind it, and granting the lock only to merges whose runners have free slots would let a merge on a busy runner be passed over without limit. The cost is that a runner can be above its capacity by one job for each project whose lock holder runs on it, plus that project's merges that have landed on that runner and have not yet queued for their archive. That second part lasts only as long as the archive's preparation; no merge or archive waits because of it, ordinary work on that runner is admitted once the load is back under capacity, and it is acceptable because a landed merge preparing its archive runs no build and no test. Only capacity is waived; restart holds and the wait for a runner to come back act on a lock holder as before, and when that hold ends a merge or archive granted the lock while held is awakened directly and admitted at once whatever the runner's load, never queued for a runner slot (housekeeping retries any failed direct release of such a holder). PR create, PR push and PR reopen (`prcreate:`, `prpush:`, `prreopen:`) run no agent -- a rebase, a push and the repository's hooks -- and take a one-at-a-time pull request turn of their own on each runner, beside ordinary capacity: one of them is active per runner, across every project placed on it, whatever the load; the others wait in the order they began waiting, ordered by nothing else. Ordinary admission neither counts the active one nor waits behind those queued, and the runner's reported load counts it, as it counts a merge lock holder (5 of 4 on a full runner). The store tells a pull request operation's row from ordinary work by the family of the execution that asked for it last (`TakesPRTurn` in `server/internal/inflight/families.go`), with no column of its own, so a takeover, a boot's reservation, a release and housekeeping's reaping treat its row as they treat any other. A PR reopen's continuation (the saved run or merge it dispatches) does not inherit the turn: at its start the turn is given back, the next pull request operation waiting on the runner takes it, and the continuation asks for an ordinary slot, in the resume tier, at its own boundary. Work starts on a runner only through admission there. A run whose family takes a slot on its workstream's runner (`UsesRunner` in `server/internal/inflight/families.go`) is admitted at its boundary: the boundary check asks last, and only when no other hold covers the run. For ordinary work, asking enters the workstream in its runner's queue and admits it while that runner's active load is below its capacity and it is the first entry that could start; a merge lock holder asks marked for that grant and is admitted immediately without entering the queue. Which entries could start is read inside the admission's own serialized transaction, and a run left waiting is acknowledged in that same transaction, so no acknowledgement lands between that read and the admission it decides, and no entry waits without the acknowledgement that makes it eligible: work queued later never starts ahead of an earlier entry that could. Admitted, the workstream holds the slot until it leaves active execution, and every later boundary of its runs finds it admitted. Queued, the run is held (owner `runner_capacity`, reason "waiting for runner <name> (<active>/<capacity>)"), acknowledged like any held run, and reads runtime status `waiting`. A wait for a slot is a waiting state, never an error, and has no deadline. A fresh run's first boundary comes before anything is provisioned, once the run has begun, and that of every other workflow that takes a slot -- a story rebase, a PR reopen, a merge, a resolve, a PR create or push, a recovery answer, an add-commit, a scope judge, a docs update -- before its first stage on the runner, an undo-only rebase's (the cancel of a rebase whose workflow is gone) before its undo, so newly placed work keeps its runner and waits in that runner's queue without starting. A rebase that ends at that first boundary, cancelled or failed while it waits, has run nothing on the runner and undoes nothing there: the story returns to the stage it came from, and an undo-only rebase leaves the stopped rebase standing for the story's next cancel. A fresh resolve cancelled there has run nothing either, but its rollback, the one way out of `resolving`, runs on the runner, so it asks for the slot the resolve never got first, and the story stays `resolving` until the runner admits it. Every new story is assigned its runner at creation, and run start assigns an older unassigned story before claiming its workstream. A run dispatch or standalone command for an unplaced workstream is refused, pointing at `hashd story runner set`. The queue has two tiers -- every workstream that has held a slot under its current placement waits ahead of every new placement -- and within a tier the further-along story goes first, by stage group, then plan progress, then waiting time (`server/internal/runnerqueue`); no rank is stored. Before it admits anything, each boot reserves a slot, whatever the runner's load, for every stage a runner is already executing -- a stage reserved, offered or started that nothing has consumed, whose workflow is open and of a family that takes a slot, or a merge lock's under the merge that took one -- for a workstream that holds no slot and waits in no queue, a merged one's archive included, so work already in flight when a server first applies admission is counted, and its run's next boundary finds it admitted. Until that reconciliation succeeds, nothing is admitted. The same reconciliation counts a stage an older workflow reserved before its boundary asked for a slot, whose offer is still to come and whose replay passes the boundary added since: every command occurrence neither consumed nor closed at its workstream's current command generation counts, reserved, offered or running. Upgrade to slot admission through `hashd restart` or `hashd start`, whose hold leaves no runner stage being prepared or reserved: a stage that a crash or a forced restart interrupts before its reservation is written is counted only from its workflow's next boundary.

A workstream's slot, or its place in the queue, belongs to the execution that asked for it last: a later execution of the workstream that asks at its boundary takes it over. A release of held runs that replays an acknowledgement enters a workstream with no slot and no place in the queue but takes nothing over, since a later execution may have asked since the acknowledgement was written. The slot goes back when its workstream leaves active execution: when the workflow that took it ends -- any workflow that takes one -- on success, failure or cancellation (its exit's `RunnerReleaseSlot`, version `runner-slot-release`; a continue-as-new keeps it). The exit names its own execution -- its run, and the run it continued as new from, since a workflow asks at a boundary before it continues -- so an earlier execution's exit, an independent rerun's, or a PR reopen's whose saved run has taken the slot over gives back nothing; when it is closed (`closed`, `closed_no_changes`); and when it is removed. A closed workstream (`closed`, `closed_no_changes`) never waits in a queue, whatever wrote the stage. A merged one is not closed: a stage is written while its execution still runs -- the archive after a merge lands -- so a slot held as the stage was written stays held until the execution that took it gives it back, and a retry of an unfinished archive (`hashd merge`, housekeeping's archive retry) asks for its slot at the merge's boundary like any work, waiting in the resume tier with the merging group, the tail of its merge. A run terminated outside workflow code runs no exit, so housekeeping releases the slot, or the queue entry, of a workstream with no open run of a family that takes one, and a dead worker leaks no capacity; a merge lock section the slot's merge started, which a terminated merge abandons to finish its runner operations, keeps the slot until it ends; the release names the execution it found closed, so one that has taken the slot over since keeps it. Each release runs its runner's dispatch pass, and so does a release of held runs -- a runner's return among them -- for each runner where a run it released waits, and every housekeeping sweep for each runner where the project's work waits: the pass admits, in queue order and while a slot is free, each entry whose run waits acknowledged at a boundary no other hold covers, and then sends `execution-hold-released` to every run on that runner that waits that way in a slot its workstream holds -- first those it admitted, in the order it admitted them, then any an earlier release did not reach. The run's own boundary check confirms its admission; the signal grants nothing. A workstream whose waiting runs have all closed gives its slot back, naming those runs' executions, so one that has taken the slot over since keeps it. A system config write that sets or resets a runner's capacity records the change through the runner queue change event, whether or not the queue moved, and runs that runner's dispatch pass once the write has landed -- `reset --all` erases the whole section at once, so it records and runs once for each runner whose override it removed -- so a raise lets eligible queued entries take the new slots in queue order, with no re-placement, and a client re-reads the capacity, and the waiting explanation built from it, after a lowering too, which admits nothing. Admission reads the capacity inside its own serialized transaction, so an accepted change governs every later admission, concurrent ones included. Lowering a runner's capacity below its active load stops nothing: running work finishes, and no ordinary work starts or resumes there until the load is below the new capacity. A restart hold and the wait for a runner to come back are not waits of the story's own: a run they hold keeps its slot.

**What the reads serve.** The runner reads (`GET /runners`, `GET /runners/{id}`) serve each runner's `capacity`, its `active_load` -- its workstreams in active execution, across every project placed on it, which can exceed `capacity` by the pull request operation holding its turn and by each project's merge lock holder running on it plus that project's merges that have landed on it and have not yet queued for their archive, served as it is without clamping (for example 3 of 2, or 4 of 2 while a landed merge prepares its archive) -- and its `queue`: every workstream waiting there, in the order admission takes them (the pull request operations waiting for the runner's turn after the ordinary entries, in their waiting order), read from the same records the dispatch pass admits from, so no client recomputes the order (a merge lock holder is admitted at its grant and is never in the queue). Each entry names its project, workstream and story label, and the facts it is ordered by: `tier` (`resume` or `new`), `stage_group` (`merging` for merging / merge gate, a merged story's archive retry among them, `pr_open` for PR open / final review, `implementing` or `provisioning`, mapped from the stage by `fsm.RunnerQueueStageGroupOf`), `micro_commits_done` and `micro_commits_total` of its plan, and `waiting_since`. The queue has no truncation or count cap; the waiting work of a project the reader cannot view is left out, as every collection read leaves it out, and `queue_withheld` says that some was. A read that fails serves `slots_error` in place of the three, never a partial queue. A failed read of a runner's queue names no project its reader cannot view, nor its work, wherever it is served -- the runner and workstream reads, the `run` row and Go, the inflight inventory, a release's outcomes: a failure in such a project says only that a workstream of a project the reader cannot view could not be read. The workstream reads -- the detail, its snapshot and the project's list -- serve the wait for a slot beside its reason as `capacity_wait`, the runner whose queue the work waits in (`runner_id`, `runner_name`), so no client parses the reason. They serve it for no other wait: the wait for a runner to come back has only its reason, a merge lock holder is admitted at its grant so it is never in the queue or in `capacity_wait`, and a wait of the story's own -- for a person or a dependency -- holds no place in a queue. A workstream read that cannot read its runner's queue fails with a 503 rather than report queued work `running`, and so does the inflight inventory. The refresh triggers are the existing events: `runner_queue_changed`, naming the runner, for every change to its slots, its queue or its capacity, and each workstream's own state changes. An entry's place moving because another entry progressed publishes nothing more.

**Waits free the slot.** A story waiting for a person, or for something outside its own work, occupies no slot, and keeps its runner placement and its worktree. The writer that records the wait gives the slot back beside its write -- the store's release, then the runner's dispatch pass, so the next work waiting there starts: the park at the human gate, the review gate's and the agent-stop gate's alike (`runflow.ParkForHumanReview`); the marker of a run blocked on a clarification (`MarkRunnerBlockedCLQAt`); the run's merge-gate exit transition to `merge_test_failed` (`ApplyMergeGateExitState`); a story rebase's conflict left waiting for its operator, once the wait is narrated (`StoryRebaseStage`); a merge's wait for the forge to answer on its PR, before it sleeps. A wait its run stays open through -- a park, a rebase's conflict -- fails its write when the release fails: the park fails and its run's exit gives the slot back, the rebase is undone and its exit gives the slot back, and the boundary check retries. A rebase cancelled while its conflict waits, or while the boundary after its operator's act waits for a slot, asks for one before its undo runs on the runner. A wait its run ends at logs a failed release, which the run's exit makes up, and so does a merge's wait for the forge, whose next execution takes the slot over at its boundary. A story waiting for another story has no slot to give back: it waits in `pending`, which it enters from planning or editing, before any run of it starts on a runner. A standalone merge's, resolve's or PR push's stops end their workflows, whose exits give the slot back. A continuation keeps its story's slot: when an operation holding it continues as another on the same story with no person in between (**Competing workstream executions**), the slot passes to the successor with the claim before the successor starts, so the predecessor's exit leaves it, whether that exit or the successor's first boundary comes first. A start that is refused gives it back to the predecessor, whose exit releases it; an unconfirmed one leaves it with the successor, and housekeeping releases it once no run of the story is open. A predecessor holding no slot hands none on, and its successor asks at its first boundary. A story gives its slot back only while it waits: for a person, for the forge, or for its turn to merge.

When the wait clears, the run asks for its slot at a boundary before it goes on, which enters it in its runner's queue in the resume tier, with the time it became eligible as its waiting time: on a full runner it stays queued, and it starts only when the runner admits it. A decision at either human gate asks at its own boundary as soon as its park returns it, before it runs anything on the runner -- a reject's reset of the checkout, an approve's re-entry -- so while it waits the story's stage still reads as parked, with its decision pending, and its runtime status reads `waiting` with the slot's reason over the park's `blocked`; cancelled while it waits, the run is cancelled at its park, the decision not acted on. An answer, a triggered run retry and an approve with no open run dispatch a run whose first boundary asks. While it waits for its person a parked run takes no slot: its check on a hold-requested signal asks for none, and a release of a hold it acknowledged there signals it rather than queueing it -- a release queues no run acknowledged at its park, the review gate's, the agent-stop gate's or a rebase's conflict, to which no decision has been delivered. One acknowledged after its gate's decision or its conflict's act, or at another boundary while its story stays parked, is about to run on the runner, and is queued as any other. A repeated approve or retry for one pending resumption keeps its one queue entry and its waiting time and starts nothing twice. A free slot never lets a story run past a wait that still stands, since the slot is asked for only when no other hold covers the run.

Go (`hashd run`) on a workstream whose work -- a run, a story rebase or a PR reopen -- is queued for a slot dispatches nothing new, whatever a new start would be refused for: it shares that work's execution claim rather than competing with it, delivers the release to it, which checks again, and answers that the work is queued on its runner, with the wait as its reason -- not a refusal; the work's singleton still prevents a second execution. A hold that covers the work is reported as for any work. The `run` row is withheld naming the wait, and the inflight board leaves the run out of `release_pending`: it is held, not missed by a release.

In the code:

- The wait for a runner is computed, never stored (`server/internal/api/runner_return_hold.go`): `coveringHolds` adds it for a workstream run whose family is `inflight.UsesRunner` while the workstream is placed on a runner absent from the boot's `holdGate.back` set, and `releaseAcksMatching` reports such a run as held with its reason.
- The runner's event stream attaching (`RegisterRunnerEventStream`) calls `runnerStreamAttached`, which adds the runner to the set when its recorded check-in version is the server's and runs `releaseAcks` -- on every such attach, so a release that failed is retried by the runner's next connection.
- The same set drives the reported `waiting` runtime status (`fsm.WaitingRuntimeStatus`, applied by `storyStatusWaits` on every read that applies it).
- The wait for a runner slot is computed as well, from the runner slot store (`server/internal/runnerslots`, the system database) rather than a hold row (`server/internal/api/runner_capacity_hold.go`).
- `coveringHolds` asks `runnerCapacityHold` last, and only when no other hold covers a workstream run whose family uses a runner (`inflight.UsesRunner`).
- For a merge or archive granted its project's merge lock (`HoldBoundaryCheckInput.MergeLockHolder`, or a `Withdrawable` grant check scheduled before that flag existed), it calls `runnerslots.Store.AdmitMergeLockHolder` instead of `Admit`, admitting the holder immediately whatever the runner's load without entering the queue, while non-capacity holds still apply because `runnerCapacityHold` runs last.
- When a non-capacity hold (restart hold, workstream pause, or runner return) holds a granted lock holder that acknowledges at its boundary (a local merge or a PR merge predating `merge-chute-hold-v1`), `boundaryAck` preserves `MergeLockHolder` in `execution_hold_acks.merge_lock_holder`: on release, `resumptionPlacement` returns false for it (and for retained pre-upgrade acknowledgements at `MergeChuteGrantedBoundary`) so neither `deleteWorkstreamPauseQueued` nor `queueForRunnerSlot` enqueues it for ordinary capacity, `releaseAcksMatching` signals it directly so its re-check admits it at once via `AdmitMergeLockHolder` whatever the runner's load, and `reapRunnerSlots` retries any failed direct release on housekeeping sweeps without queueing it or taking over a later execution's slot.
- For ordinary work, `runnerCapacityHold` calls `runnerslots.Store.Admit` for the workstream's placed runner and epoch, for the asking run's root execution (`slotExecution`: a run cycle's run), always naming the new tier, since the store keeps whether the workstream has held a slot under this placement and queues it in the resume tier when it has.
- A pull request operation (`inflight.TakesPRTurn`) asks through the same `Admit`, with the same eligibility and acknowledgement, so restart holds, pauses and the wait for a runner to come back still cover it. The store admits it while no other holds the runner's pull request turn and it is the first eligible one waiting for it, whatever the load (`fill`, after the ordinary entries); the exit, close, removal and housekeeping releases admit the next through the runner's dispatch pass. Left waiting, it is held with the reason "waiting for another pull request operation on runner <name>" (`runnerSlotReason`, which the workstream reads use too) and `capacity_wait` naming its runner.
- The eight workflows that ask only at their first boundary carry a runner admission in their context from their first statement (`withRunnerAdmission`, `awaitRunnerAdmission`): left holding no slot -- cancelled while it waits there, or replayed past a boundary its build lacked -- the next stage one puts on the runner asks first (`admitBeforeStage`, in `wholeStageRun`), on the stage's context, a disconnected cleanup one included, and a merge asks before each attempt at its merge lock (`AcquireMergeLock`'s `section.Hold`).
- A runner's dispatch pass (`dispatchRunnerSlots`) calls `ClaimNext` with `slotEligible`, which reads, inside the store's transaction through its queries (`holds.In`: the holds and the slots share the system database), which workstreams have a run waiting acknowledged at a boundary no other hold covers (`slotEligibility`), so no acknowledgement lands between that read and the admission; `Admit` asks the same way.
- The pass then sends `execution-hold-released` to the waiting runs of every workstream holding a slot on the runner -- first the ones it claimed, in the order `ClaimNext` admitted them, then any whose earlier release did not reach its run; a workstream whose waiting runs have all closed gives the slot back, naming those runs' own executions (`ackExecution`), so one that took the slot over since keeps it.
- `releaseAcksMatching` enters each released slot-taking run in its runner's queue (`queueForRunnerSlot`, `runnerslots.Store.Enqueue`, which admits nothing and never takes a slot or a queue entry over: the acknowledgement it replays may be an earlier execution's), then runs each such runner's pass, so runs released together are admitted in queue order, and reports the ones left waiting as held with their reason; it enters no run acknowledged at a park (`workflows.ParkedBoundary`) with no decision delivered to it (`fsm.HumanGateDecisionPending`), whose release goes to the run itself (`resumptionPlacement`).
- `ReleaseRunnerSlot` (`runnerslots.Store.Release`, then the pass) runs at the exit of every workflow that takes a slot (the `RunnerReleaseSlot` activity, last in each deferred close, version `runner-slot-release`), and before a merge's wait for the forge (`runPROpenLoop`), and releases only while the exiting execution asked last: its own run, or the run it continued as new from, since a workflow continues as new only after asking in that run.
- The store counts a closed workstream's queue entry (`fsm.IsClosedStage`), and a finished one's released record, for nothing, whichever path wrote the stage, but keeps a held slot until the execution that took it releases it (the archive after a merge still runs); a merged story's archive retry asks at the merge's boundary and waits in the resume tier with the merging group (`runnerQueueStageGroups`).
- Before anything is admitted each boot, `runnerSlotsReconciled` reserves a slot (`runnerslots.Store.Reserve`, whatever the load) for each live runner assignment whose workflow is open and whose root execution is of a slot-taking family -- a merge lock's stage under its merge -- and whose workstream holds no slot and waits in no queue; until that succeeds, every admission fails and is retried.
- `storyStatusWaits` reports a queued workstream as `waiting` and returns its runner as the typed capacity wait (`runnerSlotWaitingReason`, `types.CapacityWait`), which the detail, snapshot and list reads serve as `capacity_wait` beside `waiting_reason`; it returns none for the wait for a runner to come back.
- It reads the queue over every status but the wait for a runner to come back (`fsm.SlotWaitShows`, `fsm.SlotWaitRuntimeStatus`), since a decision taken at a human gate waits for its slot while the park still reads `blocked`, and a docs update dispatched after a failed run waits while the story reads `failed`; one parked on a wait of its own holds no place in a queue.
- A queue it cannot read fails the workstream read with a 503 sourced `workstream.runner_slot`, its cause as the caller may read it (`RunnerSlotsError`), as any unanswerable runtime-status input does, rather than reporting the queued work `running`; the inflight board's overlay pass fails the inventory (`inflight.incomplete`) the same way.
- Both ask `slotQueuedReason` ahead of the refusals a new start meets -- after the caller's permission and the holds the route's admission refuses on -- so the row is withheld naming the wait, and Go itself (`ResumeReleasePendingRun`) delivers the release, then answers with the wait as the outcome's reason, which the route reports as queued (`parkedRunAnswer`), dispatching nothing; `release_pending` leaves the run out.
- A wait of the story's own gives the slot back from the server-side writer that records it: `runflow.Deps.ReleaseRunnerSlotOnWait`, bound by `runnerDeps` to the activity host's `ReleaseRunnerSlotOnWait` (`api.Server.ReleaseRunnerSlotOnWait`, `releaseRunnerSlot` naming no execution: the store's release, then the dispatch pass).
- The writers are `ParkForHumanReview`, which every park goes through (`ParkStopForHumanReview`, `ParkTimeBoundForHumanReview`), `MarkRunnerBlockedCLQAt`, and `ApplyMergeGateExitState` for `merge_test_failed`; outside runflow, a story rebase's conflict gives it back in its narration (`workflows.ActivityHost.StoryRebaseStage` at `fsm.RebaseStageConflictWaiting`).
- The run workflow's parks, and a rebase's conflict, mark their own boundary `GateParked`: the check `receiveGateOrCancellation` runs on a hold-requested signal sends `HoldBoundaryCheckInput.GateParked`, and `runnerCapacityHold` asks nothing for it.
- A decision a park returns asks at its own boundary (`run:c<N>:human-gate-decision` or `run:c<N>:agent-stop-decision`) before `resumeFromGate`, whose reject resets the checkout on the runner (`ResetRejectedOnRunner`), and before any re-entry; its failure takes the park's error path, so a cancel while it waits is the park's cancel.

### Go's availability row

Clients learn whether Go is eligible from the `run` capability row
(`server/internal/api/workstream_run_availability.go`), appended to the
workstream detail, snapshot and available-actions reads -- not the list rows,
which would pay its probe for every row on every refresh. It asks the run
route's checks in route order, through the helpers the route itself calls:
`executionHoldDecision` (read without taking admission), the owner guard,
`restartReleaseCandidates` classified by exact run (`parkedRunBoundary`, which
reads every acknowledgement, as the route's release visits every one: any run
that cannot be read refuses, even when another is running; otherwise a running
one is a resume and the checks after it do not apply, and a closed one is
skipped), `runHumanGateRefusal`, the
recovery-question refusals, `noPipelineForwardRefusal`,
and the run workflow's openness through `RunActivity` (an error refuses as
unknown, never as running). A stored baseline failure keeps the row available
with a `note`, as does an unparsed baseline, whose note says Go refreshes the
target and rechecks or re-runs the baseline, and so does a current test, build or review judge-failure stop
with a complete record (`judgeResumeFor`, server records only: the note says
Go retries that judge if the branch is unchanged, and the dispatch resumes
from the same helper), and so does a stop a pause left at a seam (`seamStopFor`:
the note names the step Go continues at); agent preflight, the baseline fetch and recheck, and the
Temporal singleton stay at press time, and the row is a snapshot. Nothing on
this path signals, dispatches, deletes an ack, takes admission or fetches.

Each of the three reads shares one guard evaluation between its actions and
this row (`fsm.WithGuardCache`). The detail and snapshot reads also memoise the
run-workflow activity probe (`fsm.WithActivityMemo`), so the row reuses the
probe their runtime status already made; the available-actions read has none to
reuse. The `no_active_work` guard asks its owners through the same activity
providers, so on those two reads it reuses that memo too. Measured against the fake engine, the row adds at
most one run-workflow describe to a read, plus one exact-run describe per
parked acknowledgement. Story Detail gates Go on this row alone (TUI `story_detail.py`,
web `storyCaps`); Workstream Detail's G does not read it yet.

### The pause and the human editor

A pause is the `pause` capability row (`hashd workstream pause`,
`POST /workstreams/{id}/pause`): a request the run stops for at its next stop
point (WF.md "Workstream pauses"). It withholds no other row.

The runner picker and story runner POST share the workstream table's `runner_move`
admission. At the first slot wait, the project cancellation fence and exact
queue withdrawal run before the existing cancel-and-join. A slot grant wins
if it lands before withdrawal. Teardown on a connected, unfenced runner uses
the current placement and the checkout singleton. The placement CAS and any
unpublished review gate exit publish after commit. Offline or revoked runners
and fenced placements take the departure path with its left-files warning.

Every completed micro-commit is published before its plan step is marked done,
so runner loss or a move keeps completed progress without transferring local
state. Each push scans outgoing
history for secrets. Commit-stage PR fixes and `hashd pr push` share
`mergeflow.PublishPRBranch` in `pr_push.go`: rebase onto base under the existing
rewrite decision, scan the resulting outgoing history, and push with a lease.
The same sequence handles a base that advances before the push. If the rebase
records a dropped patch already on base, a retry keeps the original commit as
evidence and publishes the recorded result tip only while it is still the
branch's current tip. Pre-PR checkpoint pushes retain their existing behavior
and do not rebase.

A closed occurrence whose original bindings still match may release its claim
and record its failure even when a stop received no result to consume. Closure
still forbids execution and consumption. Superseded executions may record their
own ending as history, bound to their recorded run start; they cannot release a
replacement claim, change current placement state or errors, or schedule a retry.
Their history-only ending is published after commit to refresh live timelines,
without raising an alert, an attention marker or a toast on today's placement.
Moves retire earlier-placement run failures from current reads, preserving
history, pending questions, review findings and human decisions. A move retains
the old provisioning fault and its occurrence in the placement event while
clearing that standing fault; pending baseline decisions remain. These writes
apply to new endings; past missing endings are not backfilled.

The human editor's three writes are rows of the workstream table, each a
self-loop -- none moves the workstream. The secret scan's accept row is
another, mapped to the project route `hashd project gitleaks allow` uses:

| Row | Endpoint | Offered when |
|---|---|---|
| `human_edit_save` | `PUT /workstreams/{id}/files/content` | nothing runs on the story (`no_active_work`) |
| `human_edit_discard` | `POST /workstreams/{id}/human-changes/discard` | the same, AND a batch is saved (`has_saved_edits`) |
| `human_edit_commit` | `POST /workstreams/{id}/commit` | the same, AND a batch is saved (`has_saved_edits`) |
| `gitleaks_allow` | `POST /projects/{name}/gitleaks/allow` | the workstream is blocked by the secret scan with an unaccepted finding in a complete scan; choices are the acceptable fingerprints, and `repository_choices` the subset whose value may also be accepted for the whole repository (`whole_repository`) |

**The Web and the TUI offer the accept row with the other verbs.** On the
workstream page, `gitleaks_allow` renders in the actions list under its served
label ("Accept reviewed finding"), and choosing it opens a popover that lists
the row's offered findings -- by file, line, rule and commit, never a snippet or
match -- asks for the one-line reason, and posts the allow route above with
the workstream, the chosen fingerprint, the reason and the report id from
the same status read, the CLI's request. When the chosen finding is one of
the row's `repository_choices`, the popover also asks for the scope, this
occurrence (the default) or this value in the whole repository, and the
latter posts `whole_repository`; other findings show no scope choice. The
outcome (the fingerprint and scope, never the value, the commit,
"already accepted", the route's warning) shows in the popover; a refusal
renders as the full Diagnostic. No re-run follows: the person continues
with the run verb. In the TUI workstream detail footer the same row is the
lower-case y verb, gated exactly as the footer's other rows: its press
lists the row's choices the same way, asks the one-line reason in the
single-line reason modal, and posts the same request; the outcome is the
toast, a refusal the full Diagnostic in the complete refusal display.

Each route reads the workstream again and refuses a write its row does not
offer now, a caller who may not change the story (`CanChange`), or a page
read on another branch (`readHumanEditWrite`), and writes under the
worktree's write lock (`lockHumanEditWrite`). A batch is keyed by
`batch_id`, minted at its first Save (`humanEditBatchKey`); every later Save,
the discard and the commit use it until the batch is gone.

**Saved edits refuse execution.** While `saved_human_edits` holds a row for a
workstream, admission refuses its execution
(`server/internal/api/saved_human_edits.go`), and the refusal's next steps
name `hashd story discard-changes <story>` and `hashd story commit-changes
<story>` by the story's id. Every operator row is withheld
while it stands -- except `human_edit_discard` and `human_edit_commit`, which
are the two ways out of it.

A discard restores each file to the content from before its first save in
the batch; its body must carry `confirmed: true`, the person's explicit yes,
or it is refused and nothing is restored. Neither Save nor discard resumes work, stages anything, or touches the index: a discard writes bytes and never
runs a git command, because `git checkout -- <path>` restores from the index
and would erase whatever the agent left unstaged.

**The commit is path-scoped, not edit-scoped.** `POST /workstreams/{id}/commit`
runs `git commit -m <message> -- <paths>` and no `git add`
(`server/internal/api/human_changes_commit.go`). Paths outside the batch keep
their index entries and staged deltas untouched; paths inside it are committed
WHOLE from the working tree, so work that was already in those same files --
the agent's, staged or not -- lands in the human's commit and those paths'
index entries are rewritten. The preview mode states that split per path,
using B3's own record: `HEAD -> pre_save_content` is the delta carried along,
`pre_save_content -> saved_content` is the human's. The carried-work question
is asked of git (`git hash-object --path <rel> --stdin` against
`git ls-tree -z HEAD -- <rel>`), not Go string equality, so path filters and
`autocrlf` cannot make it answer wrongly. `ls-tree` rather than
`rev-parse --verify --quiet HEAD:<rel>`, which exits non-zero both for a path
that is absent and for a repository it could not read; `ls-tree` exits zero
either way and says which by whether it printed an entry, so absence stays an
answer and a failure stays a failure. Every probe here either answers or
refuses: "git could not tell" rendered as "nothing else is in this file" would
put the operator's name on work nothing established was theirs. The commit
message repeats the split. A path that has changed since its last save is
refused, not committed.

The commit's result, its still-running note and its failure next steps name the work by the story's id (`hashd show <story>`), and by the workstream's own id only when it has no story.

What the commit does NOT do: it marks no planned micro-commit done
(`microcommit_id` is NULL in the chain row), releases no pause, resumes
nothing, pushes nothing, and inherits no review. That last one is created here
rather than inherited: a final review records the change hash of the committed
tree pair `merge-base..branch HEAD` it graded, which the merge path recomputes
(`FinalReviewChangeHash`) and refuses when it no longer matches
(`mergeflow/pr_review_comment.go`). A human *save* moves no commit and so does
not move that hash; this commit does.

**Two identities, for two different questions.** The *confirm* token binds the
preview to the commit: it covers HEAD and every flag the preview reported, not
just the path names, because a hand-made commit or a `git add` moves the
attribution without touching one saved byte. A commit presenting a stale
confirm -- or none -- is refused, and the operator previews again. The *retry*
token is the operation key of the commit's intent, and must survive the commit it names, so it holds nothing
the commit moves: the pause INSTANCE (its request identity **and** its
`created_at`) and the batch's `(path, saved_version)` set. The instance rather
than the name, because request identities are client-chosen and reusable
(`--request-id my-edit-001` runs again next week): a token over the name alone
would let a later pause that saved the same content to the same paths
match an older commit's intent, be told it had already landed, and have its
guard cleared over edits that were never committed at all.

The recording failure-window inventory is the typed table in
[`server/internal/commitrecord/failure_window_inventory.go`](../server/internal/commitrecord/failure_window_inventory.go),
covering every intent and transformation operation, its surviving evidence,
and the limits of recovery.

Retry is by the commit's record, never by content or commit text. The commit
is recorded as a `human_edit_commit` intent (`commitrecord`) before it is made,
keyed by the retry token and carrying the workstream, story and acting user,
with micro-commit and run deliberately absent; the bookkeeping completes it,
which writes the `commits` row. A retry reads that intent first, settling one
an attempt left open from git by its exact parents and tree
(`commitrecord.Resolve`): matching bytes at HEAD would prove nothing, since a
no-op edit or an unrelated earlier commit produces the same bytes. A commit the
intent names is checked against the branch (`verifyBatchIsOnBranch`) before it
is believed -- believing one clears the records that refuse execution, so a
match the branch contradicts refuses rather than guessing. A batch with no
intent at all whose commit would write HEAD's own tree, content and modes alike
-- committed before commits were recorded by intent -- has nothing left to
commit: its bookkeeping finishes with no commit and no record, and the
response names no SHA. Bookkeeping after the commit (the record, then clearing
the records and the timeline frame in one transaction) runs on a detached
context, so a client disconnect cannot leave a commit half-recorded. A record
that cannot be written is logged and does not fail the commit: the records
still clear, and the intent stays open for recovery. A crash leaves the intent
open and the records standing, execution still refused, and the next attempt
finishes.

**The commit is managed execution, not a synchronous handler.**
`POST /workstreams/{id}/commit` dispatches `temporal.DispatchHumanCommit` and
returns; the workflow (`temporal/workflows/human_commit.go`) runs the commit
through `api.Server.CommitHumanEdits`. The request MAY wait on the result so an
operator still gets a SHA back, but the wait never owns the operation: a client
that hangs up, or a wait that runs out, ends the response and nothing else, and
the response says `still_running` rather than claiming an outcome it does not
have.

It is managed because the repository's commit hooks can run for minutes, and a
synchronous handler doing that is invisible to `/inflight` and to the restart
board. It is **not** managed for idempotency -- nothing makes an arbitrary hook
idempotent. The commit activity is therefore `singleShotAttempts` (no platform
rerun of hooks), and an uncertain outcome is settled by reading the branch:
workflow replay re-runs workflow code, not git, so `HumanCommitOutcomeOf`
reads this operation's commit intent, settles one left open from git by its
parents and tree, and finishes the owed bookkeeping when it names a commit. A probe that cannot read refuses rather than reporting an absence,
and the saved-edit records stand until the outcome is established.

Dispatch takes the project lifecycle lock and admission, and releases both
before the wait, so the hooks never run under a broad admission mutex. The work
budget is resolved at dispatch by `runflow.ResolveCommitStageTimeout` -- the
same resolver the agent's commit stage uses, which *refuses* `NA` for this key
rather than treating it as unbounded -- and carried on the input, so editing
config mid-commit cannot change the bound an execution started under.

**Two collisions, both resolved by ownership rather than blanket exemptions.**
The commit is admitted by `admitHumanCommit`: a restart hold refuses it, as
it executes, and the batch's own saved edits do not, while saved edits under
any other key still refuse (`refuseForeignSavedHumanEdits`). Its workflow ID
carries the batch (`humancommit:{project}:{workstream}:{batch}`), and the
`human_edit_commit` row checks that singleton itself and is withheld while
that commit runs.

Both server entries run on the **in-process** worker that `main.go` starts:
`lockWorktreeWrite` is a process-local mutex, so the activity's exclusion is
real only because the worker and the API server share a process. That
constraint is documented at the top of `human_changes_commit_exec.go`.

Serialization: `lockWorktreeWrite` (per workstream, ref-counted) is held by all
three writes from before the file is read through the rename or commit that
replaces it. The project database transaction cannot do that job -- a Save
reads the file inside its transaction and renames after the commit.

## PR Creation And Merge Actions

`create_pr` maps to the existing PR-create endpoint/workflow; `start_merge`
maps to the merge endpoint/workflow. Creation stops at the
PR lifecycle and never schedules a merge. PR push remains the separate
`pr_push` capability. At `final_review_with_concerns` the `create_pr` edge is
internal, kept for the system's PR-tracking moves (`fsm.ReconcilePRTracking`,
`runflow.EnsurePRTrackingState`), so no row offers PR create there, and
the PR-create endpoint refuses it with `pr.create.final_review_decision`,
naming reject and approve (`finalReviewPRCreateRefusal`), ahead of its
existing-PR leg, so a PR held from a FIX round is no way past the decision.

| Action | Row | Command | Endpoint |
|---|---|---|---|
| rebase | `start_rebase` (into `rebasing`) | `hashd rebase <story> [-y]`, TUI `B`, Web "Rebase" | `POST /workstreams/{id}/rebase` |
| AI resolve a rebase conflict | `rebase_resolve` (guard `rebase_conflict_waiting`) | `hashd rebase <story> --ai-resolve`, TUI `i`, Web "AI resolve" | `POST /workstreams/{id}/rebase/resolve` |
| go on after a fix by hand | `rebase_continue` (guard `rebase_conflict_waiting`; the `run` row) | `hashd run <story>`, TUI `G`, Web "go" | `POST /workstreams/{id}/run` |
| cancel a rebase | `rebase_cancel` | `hashd cancel <story>`, TUI `x`, Web "cancel rebase" | `POST /workstreams/{id}/rebase/cancel` (and the story's cancel) |

The rebase endpoint withdraws a forge_autocomplete PR's auto-merge, takes the
project lifecycle lock and admission, the owner guard and the runner-offline
refusal, refuses the states the row does not leave from with
`rebase.state.<state>`, gates on the row (`requireWorkstreamTrigger`), moves
the workstream into `rebasing` and dispatches `StoryRebaseWorkflow` under
`rebase:{project}:{ws}` with the state it admitted from and `base_sha`; a
failed dispatch returns it. The workflow runs the `story_rebase` whole stage's
steps only after the FSM admits them: `active` has no `start_rebase` edge, and
`implementing` requires `no_unfinished_implementation`. That guard reads the
retained implementation checkpoint and its plan step; Git reconciliation alone
does not finish an attempt. Its refusal names the attempt and the working
recovery actions, without an independent endpoint or client check. The workflow
runs its steps on the runner that holds the story (`runflow.StoryRebaseStep*`): rebase
(`mergeflow.RunStoryRebase`: the story branch in its existing checkout, the
original tip retained in refs, uncommitted work made one hashd-made WIP commit
before replay -- a `carry_uncommitted` intent, trailer `Hashd-Carried-Work`,
never pushed -- then `syncBranchOntoAs` onto `ws.BaseBranch` as
`OperationStoryRebase`, replaying commits only, a stop left in place on a
conflict), then -- at a conflict, on `StoryRebaseActSignal` -- resolve or
continue (`mergeflow.RunStoryRebaseContinue`, the agent or the operator's fix),
then land (`mergeflow.LandStoryRebase`: lease push of the WIP commit's parent
only, then a soft reset of the WIP commit -- `carry_uncommitted_unwind`, the
branch moved to the rebased tip with index and files untouched, so the work
comes back staged with its files unchanged -- then cleanup). The conflict agent
resolves across files and continues the whole rebase. Git's exec step captures
its rewritten pairs in the worktree's Git directory, regardless of who
continues; agent-driven replay retains complete origins without claiming
unchanged review coverage. A failed or interrupted AI resolve aborts and
retries from the rebase's input tip (the WIP commit, or the original tip),
without restoring an exact stop. Recovery refs preserve the original committed
and uncommitted work. Any ending but a landing runs undo
(`mergeflow.UndoStoryRebase`) on a disconnected context, which restores the
pre-rebase tip with the work uncommitted. An ending proven not to have reached
the rebase body returns the story without an undo, as one held at its first
boundary does: the first rebase step ran a single occurrence, and its runner
reported its failure with its workspace preparation incomplete
(`diagnosticcodec.Metadata.WorkspaceIncomplete`), its server-side preparation
failed before any reservation, or its offer was closed unstarted
(`wholeStageReachKey`). A step resumed past a stopped occurrence its runner
settled proves nothing, as that occurrence may have run the body, and is
undone. Its record
keeps the step's Diagnostic whole and offers retrying the rebase and moving the
story to another runner (`failure.StoryRunnerSet`). The stage's substage is its newest `stage_changed`
row (`fsm.RebaseConflictWaiting`), which the guard and runtime status read
(`fsm.RebaseActivity`: working is running, waiting is blocked). The workflow
accepts a landing by atomically moving `base_sha`, taking the existing return
edge and recording its `story_rebase` result. An undone rebase leaves through
`StoryRebaseLeave` (`mergeflow.LeaveStoryRebase`). Close ends a rebasing story's rebase first
(`endStoryRebase`); a cancel of a rebase whose workflow is gone dispatches
one with `UndoOnly`.

Landing work needs a current final review, with or without a PR. The
`final_review_current` guard sits on `start_merge` from `ready_to_merge` and
`final_review_with_concerns`, on `create_pr` from `ready_to_merge`, on `start_merge` from
`pr_open`, `pr_approved`, `merge_test_failed` and `merge_conflicts`; a PR's forge review and CI
gates apply on top of it. Reconciliation of a stored forge landing is the
exception on `start_merge`: `fsm.MergeAlreadyLanded`, bound by the API to the
canonical forge record or stored merged watch observation for the linked
repository-and-PR key (including a stopped watch), admits it without reading
currency or its records and without requiring branch publication parity. A
branch changed by an earlier attempt remains eligible for reconciliation.
Dispatch evaluates only its merge edge; availability still evaluates currency
for unrelated rows such as rerun and PR create. The exemption never declares
the review current. Atomic admission checks the bound reconciliation decision
before reading review records and revalidates that decision under the write
lock, retaining lifecycle locking, busy checks and ownership. PR create still
requires currency. Begin checks the forge live and
rechecks the open-PR currency and publication prerequisites before any mutation
for every API-dispatched live-open result under its route's eligibility rules,
so a watch update after admission cannot erase the check. "Current" has one definition,
`review.FinalReviewCurrencyOf` (`server/internal/stages/review/currency.go`):
the latest final review's state (`review.FinalReviewState`, which the snapshot's
`final_review_currency` also reads) is `verdict`, and the change hash it
recorded equals `review.FinalReviewChangeHash` of the branch over its merge
base now (`changehash.Compare`). The change hash leaves out context and line
numbers, so a clean rebase keeps the review current and only a change to the
story's own patch makes it stale. Two writers may link the reviewed patch to a
changed one with an operation result carrying `automatic_rebase_recovery`
(`review.AutomaticRebaseRecovery`, before and result change hashes), which the
currency walk chains from the reviewed hash: a fully verified AI conflict
resolution (`ai_resolve`), and the merge gate's own changes
(`merge_gate_changes`, `review.MergeGateChangesRecord`), recorded by each gate
phase that ends without a stop and each ownership heal that commits, from the
hash read as it entered, under the gate's claim, to the hash of the head it
left. So a rebase and the gate's own commits (migration renumber, regeneration,
whitespace fix, owned-file regeneration, and the verify phase's
`merge_doc_update` documentation commit) do not make an approval stale; any
change between the approval and a link's entry hash breaks the chain. In
`spec_mode repo` when the configured merge mode is PR, the merge gate's verify
phase (`MergeGatePhaseVerify`) writes the story's SPEC update and, when the
requirements destination is the workstream's repository and base branch, its REQS
burn as one ordinary workstream commit (`merge_doc_update`) in the workstream checkout,
after any verify-phase rebase and before the full test, holding no merge lock.
The full test then runs on the tree containing that commit, the PR carries it,
and `merge_gate_changes` keeps the approved final review current across it. The
step writes nothing in other spec modes or merge modes, in the prepare or
legacy whole-gate phases, when `HEAD` is already a `merge_doc_update` commit
(including a clean replay), or when nothing is staged; a REQS destination in
another repository or branch is left untouched. Before any rebase hashd runs on
a workstream, if the workstream's tip is a hashd `merge_doc_update` commit that would not
apply cleanly once the workstream's other commits are replayed onto the rebase
target, hashd drops that tip before rebasing the
workstream's other commits; a docs tip that applies cleanly stays and is replayed, a
docs commit buried under any later workstream commit is treated as ordinary history,
and the docs are written again at the next merge gate (or inside the merge
hold when the drop happened there). The gate
link is recorded as `code_change` without the `code_change` payload key, so it
is neither a surface nor the fault broom, and no client can record either
link (`POST /events` refuses the key). A placed workstream's runner reports the
branch's change hash with each accepted stage result
(`workstreams.runner_branch_diff_identity`). A recorded hash that is missing or
not computed is not current; a guard that cannot compute the hash now refuses
with "final-review currency could not be read", never "stale". The review package binds this
function to `fsm.FinalReviewCurrency`; the unbound default refuses. Every
surface reads the guard through the rows: `available_actions`, the merge
and PR-create endpoints, which refuse with source
`fsm.final_review_not_current` (or `fsm.final_review_currency_unreadable`,
and on merge `fsm.merge_gate_not_passed` when `merge_gate_passed` refuses
because the latest run stopped or failed at `merge_gate`)
and help naming `hashd run <ws>`, and the TUI, Web, bot and CLI controls,
none of which checks currency itself. The composite negation of
`final_review_current` and `merge_gate_passed`,
`needs_final_review_or_merge_gate`, guards the `rerun_final_review`
self-loops at `ready_to_merge`, `pr_open` and `pr_approved`, with
`no_active_work` (a PR create keeps the workstream at `ready_to_merge` while
it rebases and pushes), which is a
pipeline-forward trigger: `hashd run` from those states without a current
final review or after a merge-gate failure dispatches a run that re-runs the
merge gate (reusing a recorded pass for the same tree) and the final review.
The trigger is never fired and has no verb of its own.

A merge has one route (`mergeflow.EffectiveMergeMode`): the PR route when the
profile's `merge_mode` is `pr`, the request names `pr`, or the workstream has a
linked PR, and otherwise the local branch tip. The admission row
(`start_merge`) carries that route's dispatch refusal
(`withMergeRouteRefusal`, `server/internal/api/workstream_availability.go`,
over `mergeRouteRefusal`): no PR in a pr-mode project (`hashd pr create`), and
unpublished local commits from `pr_open` / `pr_approved` (`hashd pr push
[--sync]`), and the forge's readiness as the PR watch last read it
(`mergeflow.PRForgeReadinessRefusal`): the merge's own verdict
(`routePROpen`) on the stored `pr_watch` snapshot, never a forge call. That
refuses a change request and a PR the forge does not report ready, and admits
everything the merge handles itself: a conflict (rebased), mergeability not
computed yet (the row a backend reports for it: [FORGES.md](FORGES.md),
section 4; waited out: at the `pr_open` check every
`pr.watch.interval_active` (`PRVerdictAwaitForge`), and inside the locked PR
merge whenever its pre-merge read is blocked only by uncomputed mergeability at
the read's head, pushed by this merge or not: it asks the forge again every
10 s for at most 4 min (`awaitMergeability`), holding the merge lock and its
preparation, each read re-recording the `pr_merge` stamp, all inside the
existing bounds (WF.md, **Deadline inventory**, `pr_merge_mergeability_wait`);
still unanswered after that, the merge records a blocked forge notice naming
`hashd merge <id>` and returns the workstream to where it was dispatched from, not
from `pr_approved` to `pr_open`), a PR merged or closed on the forge. It decides only
when the snapshot is of the PR's current published head (`origin/<branch>`)
and its watch is running; no snapshot, one of another head, or a stopped
watch's (idle past `pr.watch.max_age`, disabled, or off its PR -- nothing reads
the forge for it any more) is admitted and judged live by the merge, which
starts the watch again.
The snapshot is as old as the watch's last poll, so a refusal can stand up to
one poll interval after the forge changed; dispatch's refusal asks the watch
to poll now. An unavailable row's reason is that 409's diagnostic, and its
`next_action` names the row that is the way forward when there is one in the
list -- `create_pr`, `pr_push`, or `reject` for a change request -- and nothing
for a wait. The unpublished-work comparison is local (`origin/<branch>`), with
no forge call, and claims nothing when it cannot be made. Dispatch reads the profile again after its
reload under the lifecycle lock, so its route decision uses the configuration
current at admission.

A `merged` workstream's merge row is `start_merge`, the self-transition
`merged -> merged` (`mergeflow.MergeAdmissionEdge`). It maps to the same
`POST /workstreams/{id}/merge` (`hashd merge <ws>`), which re-runs the
post-merge archive from its checkpoint. It is available when the FSM guards
pass and no merge workflow runs (`no_active_work`); the route rows keep its
verdict and carry the note that the route is not used. While the archive is
unfinished (WF.md, **Unfinished archive**), `GET /stories/{id}` serves the
same three rows under `archive_unfinished.available_actions`, built by the
workstream detail's own `workstreamOperatorActions` call
(`workstreamMergeRows`), so the story offers exactly what the workstream does.

When the PR check observes a forge-side merge, it records the landing and
archives through the merging sub-FSM's `pr_merged_externally` edge from
`await_pr_approval` to `finalize`. It does not run the local or approved-PR
merge steps to enter finalization.

PR settings and the per-request merge strategy override are held to the
backend's capability check: strategy, source deletion and completion mode
(what each backend honours: [FORGES.md](FORGES.md), section 5). The override
changes no project setting.

Before source cleanup, the archive completes PR landing evidence after its
existing credentialed target fetch. In `spec_mode repo` for a PR landing
(`state.Landing.MergeMode == forge.MergeModePR`, hashd-, forge-, or
person-merged, `External` included), `runArchiveWorkstream` runs
`completeLanding` against `p.RepoPath` before SPEC registration and decides
each artifact from that landing: SPEC is skipped (no registration, no
`UpdateSpec`) when `landing.SourceCommit` is recorded as `merge_doc_update`, or
the merge gate's documentation step completed on it -- by committing
documentation or by finding nothing to change, recorded in
`merge_gate_docs_checks` -- including clean rebase replays of either. The merge
gate records each completed documentation check through the
`merge_gate_docs_checked` run-evidence form on `/stage-run-evidence`; the
archive checks `d.FixupCommits(...).Records.IntentOperation(landing.SourceCommit)`
(`merge_intent_operation`) and `DocsChecked(landing.SourceCommit)`
(`merge_gate_docs_checked`), both served for `merge_archive` by
`mergeRecordsContext` on `/stage-context`. REQS is
skipped only when the requirements destination is `p.Repository` and
`p.BaseBranch` and `git show` on the already-fetched objects in `p.RepoPath` at
`landing.TargetCommit` and the landed commit (`MergeSHA`, or `SquashCommit` for
a squash) shows `reqs.RemoveStorySections` extracting the story's text at the
target and finding none at the landed commit, in which case `state.Burned`
carries that text and `DeleteRequirements` and `AppendDescopedToReqs` are
skipped. When nothing remains to write, archival completes without committing
or pushing to the base branch. Any undelivered artifact, any unestablished
landing (missing landing, empty `SourceCommit` or `TargetCommit`, or failed
read), REQS in another repository or branch, direct merges, and `spec_mode`
`local`, `external`, and `none` keep the existing post-merge writer unchanged.
`RecoverPRMergeLanding` rereads the forge
when source, final merge, authoritative strategy or squash identity is missing,
even when both source and final merge were already pinned. Established facts
and captured origins survive replay; a requested strategy alone does not
establish completion. The runner checkpoints the complete source observation
and delivers it through `FixupCommits.RecordSquashTransformation` and the shared
transactional transformation writer. An interruption after storage reuses that
record without duplicating rows. The enriched `merge_landed` record retains
both the squash identity and the forge's final merge identity; the
transformation's result tip remains the squash commit. Every source origin is
`combined`, including a fully observed one-commit squash; local merges retain
their existing `merged_in` semantics.

Missing objects, incomplete observations, hard transport limits and storage
failures retain the existing `commitrecord.transformation` diagnostic rather
than claim successful lineage. These records are evidence of an already landed
merge: failure to record them does not prevent story closure or source cleanup.
The archive owns recovery through its existing checkpoint, with no separate
retry ledger or per-forge reconstruction path.

The shared runner transformation callback checks the encoded squash delivery
against the issued call-report limit before sending it. A refusal sends an
undetermined failure with pinned identities through the same durable note
writer, so direct completion, external reconciliation and archive can continue;
it never delivers a truncated transformation as successful evidence. Archive
measurement and recording failures apply only to that attempt's recording copy,
leaving checkpointed origins available for a later successful retry.
The following landing write checks the same delivery limit. If the full
landing cannot be delivered, it retains the complete checkpoint and emits the
existing `merge.landed_verification` failure instead of cancelling finalization
or sending partial landing evidence.

`hashd merge <ws> --abort` recovers a dead merge through the same endpoint:
`POST /workstreams/{id}/merge {abort:true}`. It runs the housekeeping sweep's
dead-merge judgement and recovery (WF.md, **A dead merge**) and exits
`merging` by the `merge_aborted_to_pr_open`, `merge_aborted_to_pr_approved` or
`merge_aborted` edge for the state the merge was admitted from. The CLI refuses
it with any other merge option before sending (`merge.abort_conflict`), skips
the autonomy preflight and never prompts; the server refuses (409) a
workstream not at `merging`, a merge or lock section with an activity pending,
and a merge whose current stage has no recorded failure. Its capability row,
`merge_abort` ("abort dead merge"), is present only at `merging` and available
only when the same judgement reads the merge as dead; a live merge, or one that
cannot be judged, reads unavailable with the abort's own refusal as its
reason. The judgement reads the recorded stage failure before it describes
anything in Temporal. When the merge is dead, the `merging` refusals of
`hashd merge` (`dispatch.merge.already_running`) and `hashd run`
(`dispatch.run.no_pipeline_forward`) add the help line
`hashd merge <ws> --abort`; otherwise they are unchanged.
The sweep's elapsed-age failsafe skips an `acquire_lock` stamp while the
workstream's `merge:{project}:{ws}` execution is running, or cannot be read:
a queued merge waits for its turn without bound, and its age says nothing
about whether it is alive. `runner_stages.acquire_lock.timeout` applies only to
an orphaned stamp, whose merge workflow is not running; that stamp is failed
and judged as above. Every other merging substage stays eligible on age alone.

AI resolve follows where the merge gate left the workstream, not the mere fact
that the gate failed: `rebase` and `conflict` park at `merge_conflicts`, where
`start_resolve` exists, while `rebase_blocked` -- a rebase refused before it
reached any file -- parks back at `active`, where resolve 409s and run is the
working verb. WF.md's merge-gate section owns the two shapes. At `merge_conflicts`, Merge is the retry after the conflict has been fixed by hand.
`verify_failed` parks at `merge_test_failed` (`post_rebase_test_failed`),
where `start_resolve` is offered too. `fixed` (`runflow.MergeGateFixed`) maps
no exit state either: its stage move is in the FIX's own append. The runner's
`merge_gate_fix` plan write (`stageMergeGatePlan`, then
`runflow.RecordAutomaticMergeGateFix`) binds the FIX and, from
`ready_to_merge`, `final_review_with_concerns`, `pr_open` or `pr_approved`,
moves the workstream to `implementing` by the internal, unguarded
`start_merge_gate_fix` (`handOffAutomaticFix`). The `state_changed` row is in
that same assignment-fenced transaction and is published after commit. A
forge_autocomplete auto-merge is cleared before the write. The run's next
select then starts the FIX with no hand-off of its own. A FIX bound undone at
one of those states with no such move takes `handOffBoundFix` at select: the
bound-FIX admission, then `SelectAPI.StartFix` (`start_merge_gate_fix`, the
server's runner transition clearing the auto-merge first through
`clearAutoMergeBeforeFixHandOff`, then moving the stage and writing its
`state_changed` row in one transaction, `runflow.RecordBoundFixHandOff`,
published after commit). A plain `hashd run` at `ready_to_merge`, `pr_open`
or `pr_approved` with no pipeline-forward action keeps
`dispatch.run.no_pipeline_forward` (`noPipelineForwardRefusal`, which the
dispatch and the `run` row both ask) unless it is dispatched with
`--run-anyway` or carries a clarification answer
(`clarificationAnswerResumesBoundFix`). The operator's `add_commit` (whose
contract rows return `ready_to_merge` and `merge_test_failed` to `active`) and
`add_fix_commit` keep `no_active_work`, which the live run would fail. The
repaired workstream's completion leaves the stage at `implementing` until it is
verified: `runflow.ReconcileMergeReadyPR` returns its forge observations with
`ReadinessDeferred` and writes neither `EnsureReadyToMerge` nor
`EnsurePRTrackingState` (an external merge still lands `merged`, straight
from `implementing` by the internal `github_merged`; the server's
`stageExternalMergeTransition` records every external merge's `state_changed`
row in the transition's write, published after commit, and the runner sends
none), and
`runflow.HandleFinalReviewConcerns` decides a concerns verdict there as at
`ready_to_merge` (`final_review_concerns` from `implementing`, internal), its
park and FIX round refused unless the deciding run still holds the claim. The
FIX round moves `implementing` -> `active` by the internal, unguarded
`add_fix_commit` through `fsm.TransitionWorkstreamWithPlan` (`FixAppend.Transition`),
its `state_changed` row in the FIX's transaction, published after commit.
After the approval, verification and currency, the outer leg publishes the
verified head to an open PR in either workstream order, then its
`RunnerRecordRepairReadiness` (`runflow.RecordRepairReadiness`) moves
`implementing` -> `ready_to_merge`, or -> `pr_open` when the PR is open, by
the internal `merge_gate_fix_verified` with its `state_changed` row in one
transaction, keyed to the run's claim (`ErrRunnerClaimSuperseded`
otherwise), published after commit, before the passed row and
`run_complete`; a refusal fails the run through the gate's failure exit. A
retry after that verification failed (`merge_test_failed`) or was blocked
(`active`) finds the repair done at select, which returns it to
`implementing` before the reconcile by `SelectAPI.StartFix`
(`start_merge_gate_fix`, internal, `runflow.RecordBoundFixHandOff` with its
`state_changed` row in one transaction). The FIX's append at `active` makes no
such move. The
run's gate maps no exit state for
`agent_stop` (`runflow.MergeGateAgentStop`), the stops an agent's own output
caused: a failed automatic FIX, a branch build break the adjudicator did not
rule FIXABLE, verification still failing after the story's automatic FIX --
and the time-bound park, a full suite or post-rebase build or tests the
project's own `test_timeout` stopped, which returns it in place of `blocked` and carries its report on
`MergeGateOutcome.StopDiagnostic`. `parkAgentStop` hands that Diagnostic on
`RunnerParkStopInput.Diagnostic` to `runflow.ParkTimeBoundForHumanReview`,
which records it whole on the run row and the park's blocked event.
The per-commit test stage's time-bound park, a build or test command the
same `test_timeout` stopped (`TestStageResult.TimeBound`), takes the same
path from the cycle: its `landStop` exit carries the report on
`RunnerCycleResult.StopDiagnostic` with no stop origin, so approve and reject
keep the agent-stop landing's micro-commit re-run meanings.
When the run pinned `agentStopLandingChange` at its start (carried on
`WorkstreamRunInput.AgentStopLanding` through continue-as-new, and on
`RunnerCycleInput.AgentStopLanding` to every cycle for the other landings), the
workflow sets `RunnerMergeGateInput.AgentStopLanding`, and the driver returns that status in
place of `verify_failed` when the workstream is at a source of
`await_review` (`implementing`, `active`, or the merge-ready states `ready_to_merge`,
`pr_open` and `pr_approved`, whose edges are internal and never offered as a
verb); the gate emits no blocked for it. Parking from a PR state withdraws a
`forge_autocomplete` auto-merge first, as the gate's other exits do.
`runAllCompleteLeg` clears the `merge_gate` stamp (`clearStage`, not the
preserving release) and hands the stop to `WorkstreamRunWorkflow`, which parks
it through `parkAgentStop` with `stop_origin = merge_gate`. Approve there is a
plain continue that re-runs the gate after any micro-commit an operator added;
an orphaned approve reaches the same plain run through
`approveCommitsCurrentDiff`. Reject there is the same continue, with no
`humanFeedback`: the endpoint has already appended a FIX carrying the
guidance (see Rejection Findings). WF.md's agent-stop landing owns the stops
and which check-result stops keep their landings.

A surface decides nothing from that tag. `failure_type` describes a run that
has ended, and a client cannot know from it whether the server would accept a
verb now, so the conflict recovery is offered on current authority only: the
`start_resolve` action row the server computes with its guards, or the
workstream standing at `merge_conflicts`. A guard-refused row still renders its
blocked explanation. This is the general availability rule (see **UI/Server
Decoupling** in CLAUDE.md), applied here because a historical tag had been
overriding it.

`mergeflow.prCreateBody` reads the linked story once and renders the initial
plan/AC snapshot using `plan.ParsePlan`, `plan.RenderCriteriaLine` and
`pm.PromptCriteria`. Plan order and authored criterion order/text are preserved;
missing, ambiguous or unreadable mappings are identified without fabricating
provenance. This uses the existing `CreatePR` body only, with no duplicate store,
body updater or review-comment lifecycle. There are no content/count caps;
forge delivery failures use the existing publish diagnostic path.

The Web microcommit rows carry the snapshot's recorded `Criteria` and
`CriteriaReason` through `planCommitViews` without resolving them against current
story rows. Full links/reasons wrap in the row; an absent link remains absent.
These are planned associations, not evidence that a criterion was satisfied.

Workstream detail, snapshot and availability reads share
`workstreamOperatorActions`: FSM eligibility plus the existing merge profile's
PR prerequisite. `ResolveMergeProfile` supplies project/target-repository mode;
`--pr` overrides mode for an explicit merge. An untargeted workstream retains
the execution resolver's project-mode fallback. Clients use these rows for
eligibility and keep wording/layout local.

Explicit merge checks lifecycle guards, identifies an existing external PR without persisting adoption,
reloads and rechecks the guards and PR prerequisite, then announces dispatch.
A failed adoption lookup remains an error, not evidence of absence. Ordinary
availability never performs that lookup. `PRMergePrerequisite` supplies the
same missing-PR explanation/remedy to projection, dispatch and MergeBegin's
defensive execution check. Existing conflict recovery, archival, local merge
acknowledgement and forge review/CI gates remain in their existing workflows.

The merge's begin reads `forge.GetPRStatus` before final-review selection,
auto-merge withdrawal, recovery, publication or merge work for linked and
discovered PRs at `pr_open`, `pr_approved`, `ready_to_merge` and applicable
recovery routes. Only FSM admission may precede it; identification reads are
allowed. The runner initially holds the workspace for inspection, deferring
checkout rebuilding, setup and rebase healing until an open result passes
eligibility. External landing and archive prepare only repository custody and
never heal or set up the story checkout. Discovery linkage travels in
`RunnerMergeInput` and is persisted only
after status is known. A merged result carries `ForgeMergeEvidence` to the same
external landing and locked archive used by the PR loop: canonical evidence,
closure and archive must finish before success, with no rebase, tests, push,
auto-merge call or forge merge request. No-push reconciliation still refreshes
the forge documentation base; it records the original local destination and
advances it only when unchanged and contained in that base, or creates a missing
local target. Detached or differently attached shared checkouts stay in place:
isolated documentation commits advance each target ref independently, supporting
SPEC on a release branch and REQS on main. Closed, failed
and stateless reads stop
and restore with `MergeAbortTarget`, recording the closed stop or a Diagnostic
with the PR, original read failure and `hashd merge <ws>` retry. Credential
failures retain their specialized handling. An open result continues through the
existing PR loop or locked approved merge, with unchanged completion modes and
currency enforcement. `merge-pr-state-before-mutations-v1` selects this sequence
through the existing runner inputs and begin body; old histories replay their
recorded commands. A workstream already marked `merged` retains archive recovery.

The PR merge proceeds only when the forge-reported PR head equals the local
committed branch tip. `mergeflow.MergeApprovedPRLocked` checks this inside the
locked activity, immediately before the forge merge call and after every step
that can move or push the branch, on both the `pr_open` ready route and the
`pr_approved` route. It reads `GetPRStatus` from the forge already resolved
there and compares with `ComparePublishedHead`. A refused merge stops on
`ahead`, `rebased`, `behind`, `diverged` and `unverified` -- including a failed or
headless status read -- and on a PR already merged or closed, records a
blocked stop through the existing recorder, and returns the workstream to
`pr_open` or `pr_approved` through `transitionPRMergeAborted`. A later merged
refusal offers `hashd merge <ws>`: its initial read now reconciles either PR
state. No CLI flag,
REST route or bypass is added.

PR publication confirms its pinned commit with a live `ls-remote` read of
origin, through the existing authenticated Git runner, after the push succeeds.
The shared PR push leg returns that SHA to `pr push` and to `pr create`'s
publish activity; their existing `pr_publication` receipts retain it. A failed
confirmation does not enter the push retry loop or advance state. It reports
`push_unconfirmed`, with the read evidence and the existing verb to retry after
reconciliation. This is an observation at publication, not an immutable backup
or a replacement for the merge-time head check above. Earlier stages still
run locally without requiring publication; dirty-source recovery is separate.

In approved-PR chute verification, including preparation without a new rebase, each configured build, fast, full or required command that exits normally with a nonzero status runs once more immediately through `RunProjectCommand`. The repeat keeps the same checkout, HEAD, argv, environment and fast-check handoff under the existing merge lock and timeout policy. No fetch, rebase, classification, regeneration commit or side-effect restoration occurs between executions. A passing repeat continues verification; two failing exits stop through `FailPostRebaseTest` in `merge_test_failed`, with a structured diagnostic naming the command and both failures. A twice-failing fast check never substitutes the full suite or runs a third time. Both executions retain distinct references, complete console captures and individual outcomes even when the repeat passes; evidence-delivery errors fail explicitly. Cancellation, timeout, credential refusal, signals and launch failures keep their existing handling and never initiate a repeat. Other verification modes and other fast-selection fallback reasons are unchanged. This is local command verification, not a Temporal retry or a restarted preparation.

**Test verdict cache.** What verifies a rebased tree is one policy on every path, `DecidePostRebaseCheck` ([WF: Post-rebase check](../WF.md)): a clean rebase of a tree with a recorded full pass -- for exactly that tree, the full+fast pair, or a pass clean sync rebases alone carried to it (`ReadCleanRebases`) -- runs the configured build alone, or no ordinary proof when the build is unconfigured or explicitly skipped; a resolved conflict over such a tree runs the build and then the target repository's `fast_test_cmd`, falling back to the full merge-gate command when no fast command is configured; with no proof, and in automatic recovery, the full command runs. Inside the approved-PR chute (`RunMergeApprovedLocked`) the decision needs no proof, and resolution provenance is recorded only after the selected verification succeeds. Migration preparation and review stops still run, and the document-only exemption keeps its eligibility and omits the build too. The fast check reuses the both-sides touched-file handoff and fast verdict keys; a narrowed fast pass cannot discharge an unrestricted required command, even with identical argv. A preparation that needed no rebase reuses a recorded pass of the merge-gate test command for exactly the content the branch holds, is built alone when clean sync rebases carried a full pass to the branch head, and runs the command otherwise. A command that runs there still validates its exit tree, so a pass on content the command changed is not recorded for reuse. In chute and recovery modes the build and the test confirm a passing run's tree by its tracked content: the checkout fingerprint over the tree's paths (the snapshot tree's for the build, so the files a regeneration commits count, and HEAD's for the test) must at command exit match the committed tree, with HEAD unchanged, and untracked files a passing command leaves are handled by the gate side-effect policy (`build_side_effects`), not by tree confirmation. A key or git error a reading meets is logged with the workstream and the command, never dropped. A passing run whose input tree cannot be confirmed is an operational stop (`EvidenceError`), not a `merge_test_failed` park, while a passing run that changed tracked content or differs from the committed tree still parks at `merge_test_failed` with an authored Diagnostic naming the reason and the paths. The build uses the existing regeneration handling. Required commands remain independent: each preparation refreshes durable obligations, executes unpaid commands through the shared required-check loop and discharges only the commands actually paid. A build-only pass neither claims a full-command verdict nor retires unrelated failures. The `post_rebase_check` timeline and attempt evidence name the selected build or no-proof policy and the actual command executions, without manufacturing a full-test pass. A project test command's verdict is recorded under the project's `gate-receipts/` directory, one file per key. The key is the git tree of everything the command could observe (tracked changes and non-ignored untracked files, written through a scratch index so the worktree and its index are untouched), the argv with its working directory relative to the worktree root, and the resolved path and content digest of the executable argv[0] names there. Workstream, branch, destination SHA, worktree path and timeout are not part of it, nor is HEAD outside the clean-HEAD form below. When the per-commit fast check recorded the verdict, the key also carries the sha256 of the touched-file list it was handed: such a verdict is reused only for the same command, content and touched set, and never matches a full-command lookup. When the command ran with a project environment (the project's entries, with the target repo's over them by name), the key also carries the environment's digest, the sha256 of its entries' names, types and versions, never a value: every write to an entry gives it a new version, so a pass recorded under one environment is never reused for a run under another, and a key with no entries carries no digest. When the environment has a secret or a credential entry, the key carries the digest a second time as its credentials mark, and the store neither reuses nor records a verdict under such a key; the key still names the checkout, which the merge gate's judge-requested re-run compares before it runs: the checkout must still be the tested content the failed verification's key named. A checkout whose tree cannot name its content (a `.gitattributes` file or a converting attribute, `core.autocrlf` other than false, `core.filemode=false`, `core.symlinks=false`, `core.ignoreCase=true`, an assume-unchanged or skip-worktree index entry, or a submodule gitlink) is keyed by its HEAD commit instead, and only while the tree the worktree holds, written the same way through a fresh scratch index from every non-ignored file's bytes, is HEAD's tree; no stat data is consulted. A checkout with `core.ignoreCase=true`, whose tree would fold a new path into a tracked one, is never keyed that way. That key also carries a fingerprint of every HEAD path as it sits on disk, read without git's conversions (a file's bytes and permission bits, a symlink's target, and a checked-out submodule's own clean HEAD and fingerprint taken the same way; any other gitlink state is a miss), so an unchanged checkout still reuses a pass and any uncommitted byte is a miss, including one git normalises away (a line ending). A verdict is recorded only for a run that completed and left the key unchanged, with its complete output kept as captured (project-env secrets are still scrubbed by exact value through `commandexec`; URL userinfo and Authorization headers are not pattern-scrubbed because credentialed URLs are refused up front by `gitnet.RefuseCredentialedURLs` -- an admission that checks only the inputs hashd itself is handed, config values and clone and remote URLs, never the captured output, so a credential a command or hook prints itself is outside those protections and is captured as printed, and an agent's output is never scrubbed), its duration and where and for which workstream it was recorded. The latest verdict for a key wins, and only a pass is reused: a recorded fail never short-circuits a run, and a pass is reused only within seven days of recording and when its recorded duration fits the reusing site's test timeout. Expired receipts are ignored, not pruned. Only baseline commit associations (`commits` in the verdict index), the verdict files they hold, and the `content` entries that point at those files are evicted; execution records, story evidence, transcripts and `test_result` metadata are never deleted. When a story ends (close, close without changes, abandon, or its archive's completion after a merge), the verdict files its workstream recorded (`provenance.workstream_id`) are deleted and the `content` entries pointing at them cleared, except those still named by an unfinished workstream's references ((c) below) or by a commit association, which stay with the housekeeping sweep. A baseline commit association is kept while any of these holds: (a) it matches the current observed tip (`ReadObservedTarget`) of an applicable branch on its repository (the project's configured base branch, or per repo in multi-repo, and each unfinished workstream's target branch); (b) it matches an unfinished workstream's recorded `base_sha`; (c) its verdict reference is named by an unfinished workstream's `BaselineSource` (`verdict_reference`), `BaselineAcceptance`, `MergeGateAcceptance` baseline source, latest passing `post_rebase_check` row (`test_evidence` or carried `pre_rebase_pass`), or `merge_landed` row (`verdicts`); or (d) its verdict record was recorded by an unfinished workstream (`provenance.workstream_id`), where unfinished means any non-terminal stage (or a non-terminal linked story) or a merged workstream whose archive is unfinished. Any undecidable case (an empty or `NeedsObservation` tip, an unresolvable branch, or a failed read) is kept. Once none of (a) through (d) holds, the housekeeping sweep (`RunHousekeepingSweep`) reads retention through the read-only project database handle while holding the verdict store's writer lock and, under that lock, deletes the verdict file under `records/` unless a retained association or (c) still uses it, and then removes the association and every `content` entry that points at that file; an association whose verdict file is missing is removed by the next sweep unless it is retained or any repository is undecidable. A missing verdict file is a miss everywhere, including when a landing records its verification: the landing is recorded without that verdict and nothing fails, and the next provisioning, retry, or pass reuse at that commit runs the tests. A record file under `records/` that exists but cannot be read or decoded is likewise a miss everywhere, and is reported once per server process as a log warning naming the file. The merge gate's suite and its post-rebase leg, and post-rebase verification on the landing, PR and resolve paths (the gate's command and test-kind required checks), read and write the cache; build commands are never cached. The merge gate's suite, post-rebase tests and required test checks collect the repo's build adapter facts as the test stage does, before side-effect cleanup. Required checks always execute as project commands without verdict lookup or recording; a failure whose every failing test the workstream's baseline recorded before the story, named from those facts alone (never the console output, and never on incomplete facts or on build-unproven facts without a build that passed on the same content), parks with no judge, FIX or recovery question and is offered to go-anyway through the `run_anyway` availability row, whose acceptance (`workstreams.merge_gate_acceptance`, the tests and tested revision) the next gate honours for exactly those failures at that revision ([WF: Merge-Gate Recovery Decision](../WF.md#merge-gate-recovery-decision)). The merge gate's judge-requested re-run of a suite or post-rebase test failure runs through the cache without reuse, so its verdict replaces the failed one; its re-run of a post-rebase build or a required check runs as a project command, uncached ([WF: Merge-Gate Recovery Decision](../WF.md#merge-gate-recovery-decision)). In the approved-PR chute alone, a clean rebase of a proven pre-rebase tree onto a target whose every change since the tip's fork point is a workflow-owned REQS/SPEC file (`specArtifactFiles` under `SpecMode.OwnsRepoArtifacts`, one `git diff-tree --no-renames` over the whole range, failing closed) is not verified at all: `DecidePostRebaseCheck` returns `document_only` after recovery, conflicts and the migration step and ahead of the build-only decision, and the verification runs only recorded repair checks. It reads no verdict beyond the proof and records none -- the keys are unchanged, so the documents stay part of tree identity -- and its `post_rebase_check` row (gate `document_only`) names the retained proof, the covered and new target revisions and the paths ([WF: Post-rebase check](../WF.md)). Every later preparation in the same hold of `RunMergeApprovedLocked` -- both `prepareAgain` paths, the behind-base push refusal and the base re-read before the forge merge -- takes it too: the loop keeps the exemption it was last verified by (`retainedDocumentOnly`: the proof, its covered target revision and the head the preparation left) in a local, never stored, and when `ProvePreRebasePass` finds no fresh proof but the pre-rebase tip is that head, the retained proof stands and the range runs from its covered revision to the new target (`documentOnlyAdvanceFrom`). Any other verification clears it; an activity retry starts again from the first preparation's lookup. The rule is pinned per attempt the way automatic rebase recovery is: `runPRApproved` sets `RunnerMergeInput.DocumentOnlyTargetExemption` on the lock input from a `workflow.GetVersion` change before `AcquireMergeLock`, and the runner reads it from that recorded stage input, never from its own binary version, so an attempt whose history predates the change keeps its original proof rules through replay, activity retries and every later preparation in its hold. The local merge leg records no such marker. Every other narrowed post-rebase verification reads the store twice: before the rebase it looks up its proof, a full-command pass for the pre-rebase tree or one clean sync rebases alone carried to it, and its fast check reads and writes its verdict under the fast-check key, whose touched-file digest covers the both-sides list the merge gate's post-rebase fast check is handed -- the branch's own paths against the new merge base and the base's paths between the merge bases either side of the rebase -- so a verdict recorded against either side's list alone never matches it. When the fast check is selected, that proof also comes in a paired form for the plan's last micro-commit M: a passing test-stage run of the merge gate's own command for the workstream whose execution names M (the full leg), paired with a later passing test-stage fast-check run for the same workstream and M keyed to exactly the tree the rebase judges (the fast leg), both records admitted under the store's own reuse rules -- age, timeout fit, exec environment. The fast leg's tested commit must be the judged commit's parent, and the full leg's that same commit or a branch head the workstream's recorded clean sync rebases alone carried to it (`LookupStageMicrocommitPass`'s carried answer for the parent). A carried full leg pairs only with a fast leg handed both sides' paths, the base's taken from the merge base the full leg's tested commit sat on: the proof keys the judged tree's fast check with that list, as the test stage keyed the fast check standing in for the carried pass, so a fast pass handed the branch's paths alone never matches. The judged commit is also cross-checked against the newest commit the project's chain recorded for M, so it is M's own commit and not any replacement that merely shares the pair's tree and parent, and a rebase between the two passes that was not a recorded clean sync rebase, a rebase between the fast leg and the judged tree, or one over the recorded commit breaks the pairing. The fast leg's execution must carry the test stage's fast-check site, so a fast pass any other site recorded never pairs. A verification that narrows on the pair records one `test_verdict_reused` row naming both of its passes and, for a carried full leg, the rebase range it was carried across: its tested commit and the judged commit's parent. For the merge gate after a rebase, the pre-rebase full pass -- or the pair, a carried one included, or a pass carried by clean sync rebases -- plus the narrowed check on the rebased tree is what counts as full evidence: the build alone after a clean rebase, and after a resolved conflict the build and the passing both-sides fast check, whose acceptance is recorded by a `test_verdict_reused` row naming the full pass (the pair's row, or a single proof's own naming the full pass and the fast pass that rests on it); the gate then runs its other checks -- whitespace fix, up-to-date, diff and conflict-marker checks -- and finishes -- required verification, secret scan, Ready -- without running its suite again on the rebased tree; a commit those checks or the gate's documentation update make over it is verified as a rebase with resolved conflicts is: the build, then the fast check, or the full merge-gate command only where no fast command is configured or it cannot be parsed. A landing so verified carries the pre-rebase full pass as its inherited verdict. The per-commit test stage counts the same evidence for the plan's last undone micro-commit after clean sync rebases ([WF: Phase 2: Implementation](../WF.md#phase-2-implementation), **Fast check in the test stage**): that micro-commit's full pass recorded on an earlier branch head that the workstream's recorded clean sync rebases alone carried to the head the stage runs on (`LookupStageMicrocommitPass`'s carried answer), plus a passing fast check on that head handed both sides' paths, the base's taken from the merge base the pass's tested commit sat on to the current one, so the chain's whole range is one list under one fast-check key. The stage narrows on that pass without the merge gate's post-rebase decision, whatever migrations either side added, and accepts its passing fast check only once a `test_verdict_reused` row naming the carried pass, the fast check's pass the verdict store retained and the range the full pass was carried across -- its tested commit and the head -- is recorded; a list that cannot be taken or carried runs `merge_gate_test_cmd` on the head, and a fast check that fails or cannot resolve its test target, or whose pass is not retained or whose row cannot be recorded, is followed by it on the same tree, executed either way rather than answered from a recorded pass, and that run is the head's own full pass. The merge gate's own suite, when it needs no rebase, accepts the same pair, a carried one included, in place of running its command: a full pass recorded for exactly the tree it judges is reused as always, and when none is, the pair stands in, recording the same row and leading the gate's stage log with the same note. The gate's judge-requested re-run, a recovery verification and a FIX's required-verification command never consult the pair, and a pair-answered suite does not discharge a pending required verification: its recorded command runs even when it matches the configured suite. The per-commit test stage's test phase reads and writes it too, for the impl-phase test command and an automatic FIX's test-kind required verification, keyed by the argv run from the worktree root; its build phase and a build-kind required verification are not cached, and a run that exits non-zero but passes through baseline exclusion is recorded as a fail. The committed-breakage probe and the merge-gate base comparison read and write it as well. They look up the revision they would test before creating their throwaway worktree, with the key a fresh checkout of that revision would get, computed without a checkout; the lookup is a miss, and the site creates its worktree and runs, when that revision would be keyed by clean HEAD (a `.gitattributes` file or a converting attribute or setting, case folding, or a submodule gitlink) or when argv[0] resolves to a path inside the checkout. A verdict's provenance records which key form it used. Every reuse records a `test_verdict_reused` timeline row naming the command, the key form and its tree or HEAD commit, where and by whom the pass was recorded, and when. A reuse whose row cannot be recorded is not a reuse: the command runs as on a miss. A pass recorded by a runner other than a stage is reported by that runner and trusted on reuse. `hashd test [--] <command...>` also writes the cache: it runs the command in the current directory of a git worktree, computes the key before and after the run with the same key function, and posts a completed run whose key did not change to `POST /test-verdicts` with site `hashd test`. When the command returns, `hashd test` kills the command's process group, as `commandexec` does for the project test command, so a process the command left in that group is stopped. A report whose key carries a touched-file digest or a project environment digest is refused, since `hashd test` never computes one: it runs the command in the caller's own environment, without the project's entries. Its pass is reported by whoever ran it. The server attributes such a verdict only from records it holds, and the two attributions have separate conditions. The workstream is attributed when the request's forwarded run identity names a workstream whose live `runner_run_id` is that run; otherwise the verdict is attributed to no workstream and no commit. The commit is attributed, on top of that workstream, only when an implement-stage invocation is registered for it and its recorded micro-commit selection resolves; a live run outside implement, or one without a selection, keeps its workstream attribution with no commit.

## Standing Rulings

A ruling is an operator's standing dismissal of a finding, which reviewers are
told not to raise again. Rulings are the entries of
`workstreams.acknowledged_concerns` (`review.AcknowledgedConcern`), numbered
`ACK-NNN` per workstream.

| Action | Endpoint | Route class | Command |
|---|---|---|---|
| Record a ruling | `POST /workstreams/{id}/acknowledged-concerns` | `append` | `hashd workstream acknowledge` |
| Record rulings with a reject | `POST /workstreams/{id}/reject` (`dismissals`) | `trigger:reject` | `hashd reject --dismiss "<finding-ref>: <reason>"` |
| List the rulings | `GET /workstreams/{id}/acknowledged-concerns` | read | `hashd workstream acknowledged` |

The POST is append-only and allowed in every state, unlike feedback, which the
terminal workstreams refuse. Its body
takes exactly one of `finding_ref` (an internal reference `hashd review show` prints
or a stored `forge#<id>` thread reference `hashd show` prints) or
`covers` (free text), a required `reason`, an optional `class` and an optional
`clarification_id` naming an answered `merge_gate_recovery` clarification of
the workstream. A resolved reference copies the item's full text, class, file
and principle into the entry with its review and position, so the ruling does
not depend on the review row: it survives `replan` and `reset`, which delete
those rows. The source is `merge_gate_answer` with a clarification, `concern`
for a concern reference, and `acknowledge` otherwise; `reject` is the reject
path's own. Every refusal is a Diagnostic and writes nothing.

A reject's `dismissals` (each a `finding_ref` and a `reason`; the CLI splits
each `--dismiss` value on its first colon) go through the POST's checks and
resolver, with source `reject`, before the reject writes or signals anything:
one that does not resolve refuses the whole reject. Mixed internal and forge
batches resolve only against the target project's and workstream's stored rows,
before `clearAutoMergeBeforeExit` as well as under the lifecycle lock. The
admission and reject guards still apply. Forge references read the existing
`pr_review_findings` ledger, including resolved and absent rows, and copy the
complete body and path/line into the ruling's covered text and file location.
They neither refresh the forge nor resolve threads. Replacement findings
(including empty input) do not suppress explicit dismissals. Each reject continuation
that acts records them through `runflow.AppendRuling` before its signal or dispatch,
so a retry after a failed delivery finds them present. The signal to a parked
run and orphan recovery record them beside their guidance. A reject that
appends a FIX -- at a merge-gate stop, after completion or at an open PR --
writes them in the FIX's own transaction, after every FIX refusal, so a
refused FIX records none. `feedback`, `@directive` text and findings left out
of `findings` never record a ruling.

`runflow.AppendRuling` (`server/internal/runflow/rulings.go`) is the one writer;
it lives in runflow so the run workflow can record through it too, as the
autonomous nit-only dismissal does (source `auto_dismiss`, author `hashd`, actor
`system`; see final_review_with_concerns below). It reads,
dedupes, assigns the next id and saves the column in one `BEGIN IMMEDIATE`
transaction, so overlapping writers land with distinct ids. A ruling whose
covered text and reason match a standing entry writes nothing and returns that
entry with `recorded: false`. A new ruling records a `ruling_recorded` timeline
row in the same transaction, announced by `timeline_entry` after commit.

## Rejection Findings

`GET /workstreams/{id}/review/findings?project=...` returns source-labelled
Markdown and whether rejection at the current gate creates a FIX. Optional
`include_forge=true` fetches open, current forge threads through the existing
PR-thread reader, which reconciles the durable findings ledger and fetches the
tracking ref before checking head parity. The read does not dispatch a workflow
or resolve a forge thread. The detail surfaces read the forge review from
`GET /workstreams/{id}/pr/threads` instead: the same reader, serving every
thread with its classification and the PR-head provenance, labelled rather than
withheld when local work is ahead. Reject's selection, its omission of outdated
threads, and, for an explicit `include_forge`, its withhold with a 409 on
local-ahead are unchanged. Both findings
export and story lookup require the server's configured operations root. The same server selector supplies default findings to rejection
and export; clients never choose a historical review or format forge threads.

The reject row of `available_actions` carries `include_forge` while the current
PR has unresolved review threads (`withRejectForgeDefault`,
`api/workstream_availability.go`): the thread half of `attention_count`, set
after every hold, refusal and ownership check has had its say, only on an
available row and only where the findings read takes forge findings
(`rejectFindingsScope`, `api/reject_findings.go`, which the read itself
answers from). The findings read serves the same row in its
`available_actions`, so an interactive reject starts with
`include_forge=true`, and `hashd show` adds `--include-forge` to each
recorded reject step, keeping its guidance and description, or, with none
recorded, offers `hashd reject <story> --include-forge` in place of the
state-derived reject, beside any merge it offers. The detail and snapshot
reads take `attention_count`'s thread half from the same observation the
reject row was decided by (`operatorAvailability.prThreads`). It is a selection default, not a permission and not a count of
findings: the badge counts every unresolved root, while the selection keeps
its own eligibility (current, non-empty threads, plus current review-level
change requests) and its head-parity withhold, so the two numbers can differ.
The Web rejection form (full page and inline, `RejectFindings.ForgeSelected`)
starts the forge checkbox checked from that row only once the
`include_forge=true` read returned findings; an empty read leaves it
unchecked, and a withheld or failed read leaves forge findings unselected and
disabled. The operator can still edit or deselect every source, and the form
submits exactly the edited selection through the same findings override. The
TUI's `PRRejectModal` keeps its own default: it loads with `fetch_forge=False`
and starts forge findings included whenever they are available.

The PR panel is one server object, `presentation`: `/pr/threads` builds it from
its own read and `pr_readiness` from the PR watch's latest snapshot. It follows
the error grammar: a one-line title, each blocker once, the reviews and threads
that apply to the current PR head with the commit each was given on, at most one
next step chosen from the same read's `available_actions`, and details a client
folds. A review on an older commit, an outdated thread and a thread a reject
carried into a FIX (`pr_review_findings.folded_into_fix`, written in the FIX's
own transaction) go to details. A carried thread is current again once its
author reviews after the fold and leaves it unresolved, because a FIX is not
proof of a fix. Hiding older evidence decides nothing: readiness and the merge
guards judge as before, and a restriction the forge still reports is stated as
a live blocker.

`POST /workstreams/{id}/reject` accepts optional `findings` (Markdown sections)
and source options `include_forge`, `no_local_findings` and `no_forge_findings`.
Omitted `findings` uses the latest applicable internal final review; at `pr_open` and `pr_approved` it also reads the PR's open forge
threads and the bodies of current changes-requested reviews (submitted against
the PR head, or undatable), with or without `feedback`. At the other gates
`include_forge` requests those forge findings and they are otherwise left out.
A failed default forge read refuses the reject before any write
(`reject.pr.findings_read`); a default read withheld on local-ahead carries on
without the forge findings and returns the withhold as a
`reject.pr.forge_withheld` warning, where an explicit `include_forge` refuses
with a 409 under the same `reject.pr.forge_withheld` source, reporting that the
forge has not reviewed the latest commits yet, with the withhold notice as its
explanation. An explicit array replaces the complete selection, including an empty
array, and never reads the forge. Replacement findings conflict with all source
options, including when a CLI replacement file or stdin is empty.
`no_local_findings` skips internal selection; `no_forge_findings` skips forge
loading and excludes both threads and review-level requests. Both omissions
may be combined and only subtract from the gate’s existing selection; neither
enables another source. `include_forge` conflicts with `no_forge_findings`.
Conflicts return a Diagnostic before auto-merge withdrawal or other reject
side effects. Explicit dismissals remain usable with replacements and omissions
through the existing ruling path. `feedback` is separate additive human guidance
that takes precedence over findings; a FIX needs findings or guidance. Non-FIX gates
retain their existing rejection semantics and refuse findings options.

Repeatable `--exclude-finding <ref>` (`exclude_findings` on REST) subtracts only the named stored identity from this reject. References must resolve within the target project and workstream before any mutation or forge refresh. A valid reference outside the selection removes nothing and never enables or loads its source. Exclusions record no ruling, resolve no thread and do not affect later rejects. They conflict with replacement findings, including empty files or stdin; explicit dismissals remain usable with replacements. Automatic selection and FIX thread bookkeeping retain identity even for duplicate wording; replacement Markdown matching is unchanged.

Interactive clients load a draft at entry, show internal findings included and
forge findings excluded, and submit the edited selection without reloading it.
A failed forge load is shown and that section cannot be selected. The TUI reject
modal, the web reject page and the Telegram reject draft all show a
`reject.pr.forge_withheld` refusal as not yet reviewed, with the server's notice
naming the reviewed head. Each excludes the forge findings without blocking a
local-only reject, and offers push only when the workstream's `pr_push` row is
available. Real read failures
keep the fetch-failure handling. No review
record or forge resolution is changed. FIX creation validates and saves the
submitted Markdown and guidance before dispatching through the existing lifecycle
guards. The fresh FIX prompt consumes its task description; ordinary review
feedback from that FIX's own retry loop remains scoped to the same microcommit.

At a merge-gate agent stop (`awaiting_human_review` whose latest run row
carries `stop_origin = merge_gate`), `POST /workstreams/{id}/reject` appends one
FIX built from `feedback` alone through the same FIX build and plan CAS as the
post-completion and PR-state rejects (`plan_changed` reason
`reject_merge_gate_stop`). It refuses `reset`, empty `feedback` and any findings
option with a 422 before anything changes. `placeMergeGateFix` writes the FIX,
the expiring `rejecting` marker and both evidence rows -- `microcommit_added`
and `plan_changed`, each carrying the FIX id and the parked run -- in one
transaction before the decision is delivered, and publishes the rows after it
commits. A live park keeps the status at `awaiting_human_review` and then
signals a reject carrying no feedback. While the marker stands a re-issued
reject is refused. The evidence rows identify the pending reject's FIX by its
id after the marker expires, wherever add-commit has since put other commits:
while that FIX is undone, a reject with the same guidance delivers it rather
than appending another, whether the run is live or closed, and writes whichever
evidence row it lacks; a reject with different guidance is refused with a 409
naming that FIX. A FIX without such rows is not a reject's and is left alone. A
definitely refused signal restores the plan and clears the marker in one
transaction (`takeBackMergeGateFix`), which records the take-back so the earlier
rows no longer name a pending FIX. An orphaned park places the FIX the same way,
transitions to `active` through `reject` and dispatches one plain run; a
refused dispatch takes the FIX back while still `active`, then restores the
park with a compensating `state_changed`.

At `pr_open`, `POST /workstreams/{id}/merge` may record a forge rejection but
does not change state. Existing server `available_actions`
therefore continues to offer merge (check again) and reject (create a FIX) to
CLI, TUI, Web, and bot. The reject handler atomically writes the FIX plan and
`active` status through its existing plan CAS; a forge verdict does neither.

The reject row and the reject endpoint are one decision
(`RejectAvailability`, `server/internal/api/workstream_reject_availability.go`).
Its activity half is `no_active_work` in every state reject runs in: the
`reject` edge at `awaiting_human_review`, the edge each extended reject performs
(`RejectAdmissionTrigger`), and at `active`, which performs no edge,
`fsm.NoActiveWorkAvailability`. The row keeps the failed guards, lookup
failures (`GuardResult.Err`) included. `requireRejectAvailable` evaluates the
same composed row, with fresh probe memos and guard cache, first as the route's
preflight -- before a `forge_autocomplete` PR's auto-merge is withdrawn -- and
again under the route's lifecycle lock, before feedback, rulings, a FIX, a gate
signal or a reset. It chains `fsm.GuardFaults` as the refusal's cause. In a
`forge_autocomplete` project the route takes the workstream's execution claim
(`AcquireWorkstreamExecution`, named `run` as the gate signal stores it) before
the preflight and holds it through the withdrawal and the decision, so no
workflow can be dispatched between the preflight and the forge write. The decision's own transitions
-- the parked run's resume and orphan recovery -- are internal, since the
admitted decision and its continuation claim must not refuse themselves.

Story forward actions share `storyContentQuestionsRefusal`: pending story-scoped
clarifications of kind `question` block approval/acceptance, splitting, requesting
an Arc proposal, starting implementation and approving a ready Arc plan when
`clarificationBlocking` says they block (including absent urgency). The split's
`breakdown_proposal` is excluded. Served action rows use the same check; the
refusal names the questions and `hashd answer` with the story and project.
The computed Arc recommendation is independent of this admission check.
Answer paths, accepted Arc planning and `draft_failed` are unchanged.

An implementing story takes the direct content edits (`update-criteria`,
`update-fields`) until its workstream's first `breakdown` runner-substage
stamp, as an approved story does (`preBreakdownEditable`, read in the edit's
own write transaction, which serializes against the stamp's); the same
transaction rewrites a seeded workstream plan's story-derived head
(`plan.WithStory`), so the breakdown plans from the edited text. From that
stamp on, in this run or any later one, it takes no edit: its criteria and
content change only in planning, which `hashd replan` returns it to. Its
`update_criteria` refusal
(`story.content_locked`) names the replan that keeps the most of its workstream:
from the micro-commit in progress, or whole when none is undone
(`implementingReplan`). `POST /stories/{id}/edit` on it is refused
(`edit.state_ineligible`) with the full replan as its next step
(`storyEditUnavailableErr`).

### Forge Review Feedback Adapter Contract

The adapter requirements for forge review feedback, a design that is unshipped and at a held checkpoint, are in [FORGES.md](FORGES.md#7-review-feedback-adapter-contract).

## Public Interface Changes

CLI commands, subcommands, flags, and REST API patterns are public interfaces.
Changing or adding them requires explicit maintainer agreement on naming,
placement, and behavior before implementation.

Every `hashd` command must work non-interactively. Commands that prompt for
confirmation need a non-interactive confirmation flag, and commands that ask
for values need flags or arguments that provide those values in scripts.

## Event Bus And Durable Events

The server's in-process broker delivers live notifications through
`/events/stream`. There is no external forwarder. Fan-out does not wait for slow
consumers; full subscriber buffers drop frames. This SSE endpoint has no replay;
clients recover state and recorded history through REST reads.

FSM workstream and story transitions (the `fsm.TransitionWorkstream` family and
`fsm.TransitionStory`) insert their `state_changed` / `story_changed` row in the
CAS transaction that writes the status, through `RecordStateChanged` /
`RecordStoryChanged`, from the status the CAS compared against to the new one; a
failed insert rolls the status back, and a refused or no-op transition writes
nothing. They publish the frame only after that transaction commits: themselves
when they own the commit, otherwise through the caller's collector
(`fsm.CollectTransitionPublication`), which the caller runs after its own
commit. Notification emitters record durable events in SQLite alongside live
publication. A delivered frame does not by itself prove an event row: some
frames, such as `PublishStoryChanged`'s, record none.
The project-scoped emitters whose frames can carry `attention` -- the
`Emit*`/`Record*` paths for `state_changed`, `operation_result`,
`story_changed`, `clarification_changed`, `run_failed`,
`run_closed_externally`, `run_complete`, `blocked` and timeline entries -- write the row first and publish only once it
is written, so a client a frame wakes finds the row on its next read.

Every standing row the server serves -- on the workstream detail, list and
snapshot reads and the story detail read -- carries a `tier`, one of three alert tiers the server picks from
the row's `kind` (`fsm.AlertTierFor`, `server/internal/fsm/alert_tiers.go`).
That table is the only place the tiers' kinds and display durations are
written (`fsm.AlertTierDuration`); clients never compute a tier.

| tier | display duration | kinds |
|---|---|---|
| `ordinary` | 20 s | `clarification`, `arc_decision`, `review_blocker`, `required_change`, `unknown_target_repo`, `target_repo_disagrees`, `operation_continuing`, `operation_cancelled`, `operation_discarded`, `operation_landed`, `stored_references_reported` |
| `bigger` | 60 s | every other kind: `run_failed`, `run_blocked`, `interrupted`, `provision_error`, `baseline_failure`, `baseline_unparsed`, `baseline_accepted`, `discovery_failed`, every event-row kind, every other `operation_<outcome>` (`operation_blocked` included), `automation_waiting_on_owner` |
| `sticky` | none | none: no standing kind is sticky now |

A kind with no entry is served as `bigger`, and the server logs a `WARNING:`
line naming it, once per kind per process. A test fails when a kind on the
closed standing list below has no entry.

Every standing row's `kind` comes from one closed list,
`server/internal/standing`, each kind with a one-line description. A producer
whose kind depends on its input reads it from that package's named domain --
the run statuses, the operation outcomes and the event types it turns into
rows -- so a value outside the domain produces no row rather than a new kind.
A story rebase's landing takes `operation_landed` from its payload instead:
`succeeded` stays outside the outcome domain.
The same package builds the condition vocabulary an automation may name: every
failure-catalogue code (`failure.Codes`, described by its cause) and every
standing kind, looked up by exact name only (`standing.LookupCondition`). A
kind that equals a code name is refused when the vocabulary is built. The
package imports only the stdlib and `failure`, because the project-config
loader validates against it and `fsm` imports `config`.
`TestStandingRowKindsAreListed` runs each producer over its domain and fails on
a kind the list does not hold.

Every automation run is recorded as one `automation_run` event
(`server/internal/eventbus/emit_automation.go`): `EmitAutomationRun` outside a
transaction, `RecordAutomationRun` inside one, whose publisher runs after
commit. The events row and the frame carry the same record: `project`,
`item_kind` and `item_id` (also as `workstream_id` or `story_id`, so the
item's timeline picks it up), `automation`,
`condition` (the standing kind or failure code it matched), `condition_id`,
`head_sha`, `action`, `settings` (the values the action ran with), `acted_as`
(the item's owner), `outcome`, `checks`, `rerun_includes_dependents` (every
job the re-runs hashd asked for can have re-run with them, including those of
a re-run whose outcome is unknown),
`needs_queue` (the required checks not passing at head that the run did not
re-run, whatever its outcome), `unmet_gates`, `forge`, `diagnostic` (the
originator's, with its `failure_code`) and `content`. `outcome` is `requeued` or `needs_queue` (both
name their `checks`), `unsupported` (names its `forge`), `not_applicable`,
`deferred` (names every unmet gate), `waiting_on_owner` (carries, as its
`diagnostic`, the forge credential refusal the owner meets, with the steps that
let them act) or `failed` (carries its `diagnostic`). A record missing what its outcome names is refused, and
nothing is written. The row's `content` is the plain timeline line for the
outcome, for example `hashd re-queued build <check>`, so the item's timeline
read shows it as it is; its `data` is the whole record. Nothing in the record
is truncated.

A project's automations are read and written over REST
(`server/internal/api/automations.go`): `GET /automations/vocabulary` (every
condition and every action with its settings), `GET /automations/autocomplete`
(the vocabulary's names for completing `when` and `do`), and under
`/projects/{name}/automations` the list, add, `PUT .../{automation}/enabled`,
remove, and `GET .../{automation}/log`, every `automation_run` record that
names the automation, still served after its entry is removed. Every write
takes the project lifecycle lock and goes through
`config.UpdateProjectConfigRaw`, and the pending config must pass the loader's
own validation (`config.ValidateProjectRaw`) before anything lands. Add writes
the entry off and names the `hashd automation on <name>` step; it also refuses
`requeue_build` with no checks and an action the project's forge cannot do.

Writing automations needs a server administrator. An automation acts on each
item as the item's owner, with the owner's own credentials, so whoever sets one
up can have work done in a teammate's name. `requireAutomationAdministrator`
(`server/internal/api/admin_guard.go`) asks the same `serverAdministrator`
question restart holds and system-scope config ask: in team mode only an
`owner` or `admin` passes, a request with no signed-in user and a plain member
are refused with 403s that say different next steps (source
`project.automations.forbidden`), and an auth store that cannot answer is a
500, not a privilege verdict. In solo mode the one user is the administrator.
The guard covers add, on/off and remove, and the general project-config writes
whenever they touch the list: `PUT /projects/{name}/config` and
`POST /projects/{name}/config/reset` on the `automations` key or a key under
it, and a reset of every override when the project has an automations list.
`PUT /projects/{name}/config/batch` cannot write the key at all. The list, the
vocabulary and the log need only what reading the project needs, so every
project member may read them.

The automations engine (`server/internal/api/automations_engine.go`) runs in
the server. An alert raise hands it the raised condition (the event's kind and
failure code, `api.Server.applyAlertChange`), and each housekeeping sweep hands
it every workstream's active alert conditions (`api.Server.sweepAlerts`), the
only observation that may retry a deferred action. For each enabled automation in the
item's freshly loaded project config, in config order, a raised row matches
only when its `kind` equals `when` or its non-zero `failure_code` name does;
nothing is inferred, so a row without a `failure_code` never matches a code.
Three guards apply to each match. First, nothing is dispatched while the
action's run on the item is open, whichever automation started it: one
decision dispatches an action once per item, and the publish probe of
`automation:{project}:{workstream}:{action}`, asked once per action per
decision and before any history read, holds a dispatch back while the run is
open. A run writes its record before it closes, and only the engine starts
runs, so a run the probe reads closed has its record in the history read that
follows. A probe that cannot answer holds the action back too, and the item's
next observation decides again: a run left open behind it could record and
close between the history read and the start, and the workflow-ID singleton
refuses only a start while a run is open. Second, an automation acts
at most once per unit: its condition on the item at the workstream's recorded
head (`last_commit_sha`), or at the standing condition's id when no head is
recorded. A recorded outcome other than `deferred` or `waiting_on_owner`
consumes the unit (`eventbus.ReadAutomationRunsAt` over the
`ListAutomationRunOutcomesAt` query), so a later failure at the same head, or
the same condition raised again, dispatches nothing until the head moves, and
an unreadable `automation_run` record in the project stops the decision rather
than reading as nothing recorded. Third, a story, or a workstream without an
open PR (none recorded, or merged or closed), is recorded `not_applicable` and
nothing is dispatched. A deferred unit is dispatched again only from a
housekeeping-sweep observation, while its condition stands at that head, and
only after every match that has not acted yet: every frame naming the item is
an observation, the action's own progress frames and run record included, so
retrying a deferral on a frame would let each attempt start the next, and the
gates a deferral waits on are forge state no frame announces. A deferral never
holds the action from another automation either, so two automations naming
the same action on one condition both get to act. Only one run of an action
is open on an item at a time, so each sweep retries one deferral of the
action, and the deferrals take turns: each sweep starts after the one the last
sweep retried, so a later entry that is ready is not held behind an earlier
one that keeps deferring. A deferral is recorded once
per unit while nothing else is recorded there: `RecordAutomationRun` writes no
`deferred` record over a unit whose newest record is one, keyed on the head the engine matched at
(`AutomationRunEvent.TriggerHeadSHA`) rather than the head the action read, so
occurrences matched with no recorded head stay distinct. Fourth, before it
dispatches, the engine asks whether the item's owner can act on the item's
forge: `resolveOwnerForgeAuth` (`server/internal/api/forge_credentials.go`),
the credential decision `resolveForge` itself makes, for the linked story's owner
and the repository the action resolves its forge for, asked once per decision.
It runs `forge.ResolveAuth` through `resolveForgeAuth` with the mode branch
unchanged, so no other user's or the server's credential is consulted. When the
owner has no credential (`AuthMethodMissing`), or a team-mode workstream has no
owner, the engine makes no forge call and records `waiting_on_owner` with the
same refusal `resolveForge` would give, titled with the automation and the
owner, and for a missing credential the forge's own `AuthResolution.Instructions`.
A wait does not consume the unit, so the first observation -- a frame or the
sweep -- that finds the owner able to act dispatches. The run resolves its
forge through the same decision (`Server.ForgeForOwner`), so an owner who can
no longer act by its plan or its re-run is refused with that wait
(`mergeflow.OwnerWaitError`) and the run records `waiting_on_owner`, never
`failed`, having asked the forge nothing. A credential read
failure, or a CLI auth check that failed rather than answered, is an error of
the decision, logged and decided again at the next observation, never a wait:
`forge.Forge.CheckAvailable` returns an error for a check cut off by its own
deadline (matching `forge.ErrTimedOut`) or its caller, and for an auth check
whose output does not say the login is absent or rejected -- a network, TLS or
server failure, or nothing it recognises (`authCheckFailure` in
`server/internal/forge/availability.go`) -- and `resolveForgeAuth` reports it
when no stored token answers instead. `RecordAutomationRun` writes nothing for
a deferral or wait that repeats the unit's newest record
(`AutomationRunHistory.repeats`: the same deferral, or a wait for the same
owner with the same Diagnostic title, whichever occurrence of the condition it
matched), so occurrences standing together at one head converge on one record,
and records any other, so a unit's newest record is what the engine last
decided there: a wait renewed after a deferral, or for a new owner, is recorded
at the same head. The wait is a standing row on the workstream, kind
`automation_waiting_on_owner`, derived in the current-errors assembly
(`automationWaitRows` in `server/internal/api/current_errors.go`, on the detail
and list reads alike) from each wait record still the newest record of its
unit (`ListOpenAutomationWaits`, the unit `ListAutomationRunOutcomesAt`
reads), while it is at the workstream's recorded head, its condition still
stands among the item's errors (any row its `when` matches at a head; the
condition id itself with no head), and the user
the wait names (its Diagnostic's `owner_user_id`, absent for an item with no
owner) still owns the workstream, and no run of its action is open on the
workstream (`waitsWithoutLiveRun`: the engine dispatches only once the owner
can act; the wait record stays in the log). So it clears when the condition
clears, the head moves, the engine dispatches the run, a run consumes the unit
or the workstream changes hands. An
automation's `when` may not name a kind the automations engine itself raises
(`standing.Kind.RaisedByAutomations`, today `automation_waiting_on_owner`):
project config validation refuses it with a Diagnostic saying why, since every
row the engine raised would be a new condition for it to act on -- with no
recorded head each wait is a unit of its own -- without end. Matching stays
exact kind or failure-code equality; the engine never inspects a row's payload
to decide; workstream assignment publishes no frame, so the engine decides
again for a new owner at the next observation, the sweep at the latest. The engine never withdraws, suppresses or
retires a condition. The action runs as the item's owner in both modes,
through one code path.

The Telegram bot opens a project event stream and polls `GET /alerts` under each
paired user's keyring credential. It sends server-marked `attention_toast`
events and newly visible alerts privately, preserving the first-poll/no-replay
rule and the existing ten-second poll. Before each send, `GET /telegram/delivery`
resolves only that caller's bound private account, validates the stored alert
recipient or work's owner, and rechecks the existing project access policy.
Project and binding changes invalidate queued sends. Unbound users receive no
Telegram notifications; there is no shared chat setting or fallback. While a
person's Telegram alert-messages setting is off (`PATCH /telegram/binding`
`{"notifications": false}`; every pairing turns it on), the delivery read
refuses that person's referenced notifications by returning zero, so the bot
sends nothing and moves past them, and it still serves the no-reference binding
read, which reports the setting, so the bot keeps the binding. Turning the
setting on from off stamps `users.telegram_notifications_on_at`, and the read
also refuses an alert that became visible before that stamp, so an alert raised
while messages were off is never sent, even when they are back on before the
bot's next poll. The Web's Telegram card under Settings > Profile reads the
binding through the no-reference read and switches the setting through the same
PATCH; both resolve the caller as `personalOwner` does, so solo's keyless
loopback caller is the owner. Solo uses
the same private pairing path. Telegram requires the user to open the bot and
Start; rejected deliveries log an actionable Diagnostic directing re-pairing.

Side effects that must happen as part of a transition belong in the Go server
transition handler, next to the CAS write. They do not belong in a subscriber:
subscribers can be down, race the transition, and require catch-up machinery.

This contract does not make every SQLite insert a state-change event. Output artifacts in `transcripts`, agent usage records, and log files preserve evidence; storing them does not itself require a duplicate `events` row or a bus notification. Transcript consumers read the stored content through REST. Any accompanying lifecycle change or user-facing notification still goes through the FSM/emitter contract. If a live consumer needs to refresh when an artifact changes, identify that consumer and publish an appropriate notification through the Go emitter; do not send full output blobs over the bus merely because they were stored.

### Wire format

The broker carries the typed event struct directly -- no wire encoding, because
the publisher and the SSE bridge are in the same process. The topic
`b"project_name\x00event_type"` exists only for the SSE bridge's `project`
prefix subscription.

When a frame reaches a client, the SSE bridge JSON-encodes the struct
(`eventbus.EventJSON`, validated against the typed registry) and writes it to
`/events/stream`. Clients (TUI, Telegram bot) consume that JSON via
`SseEventSubscriber` and decode it with `event_from_json`.

### Cross-language wire-format contract

The live contract is Go `json.Marshal` (the msg struct's json tags) against
Python `event_from_json` (the msgspec Struct's `tag=` and field names). A
field-tag typo on either side silently breaks every subscriber, so it is pinned
two ways:

- `server/internal/eventbus/contract_test.go` (`TestRegistryCoversEveryPythonTag`)
  parses every `class X(BusEvent, tag="...")` in `bus_events.py` and asserts each
  tag is in the Go registry (`registeredEventTypes` in
  `server/internal/eventbus/decode.go`), so no Python-decodable event type is
  one the SSE bridge would drop as `UntypedEventError`. Every union member
  derives from `BusEvent`, which declares the `attention` member the SSE bridge
  adds to every frame from `notify.FrameAttention`, and the `attention_toast`
  and `attention_title` members it adds to an attention frame from
  `notify.FrameToast` and `notify.FrameTitle`
  (`TestEveryPythonTagDeclaresAttention`).
- `packages/hashd-client/tests/test_sse_event_subscriber.py` decodes SSE JSON
  frames end-to-end through `event_from_json`.

Adding an event: define the Go msg struct with json tags, register its type
string in `registeredEventTypes`, and add the matching `BusEvent` Struct -- same
`tag=`, same field names -- to `bus_events.py`. The contract test fails loudly
if the Go registry and the Python tags drift apart.

### Attention selection

Every event the server serves carries a boolean `attention`, computed on read from one selection in `server/internal/notify`; it is on the event list reads, on `GET /events/{id}` and on `/events/stream` frames, and it is never stored.
An attention event whose title names a workstream or story also carries `attention_title`, the server-composed title of its class's toast, byte for byte, whether or not that toast still reaches the desktop (`notify.FrameTitle` for a frame, `notify.RowTitle` for a row): a workstream is named by its linked story as `<story id> (<workstream id>)`, or by its id alone when it has none. It is served beside `attention` on the same reads and frames, computed on read and never stored, and omitted for an event that is not selected, for `engine_degraded` and for a title that names no id. The member is not `title`, which `operation_result` frames already carry.
An attention frame whose event still raises an event toast also carries `attention_toast` true (`notify.FrameToast`, on `/events/stream` frames only). An occurrence that raises an alert (WF.md "Alerts") is announced by the alert, so its event toast is retired: one problem, one alert. The last column names what still toasts. The TUI and Web raise an event toast only from `attention_toast`, and the desktop notifier by the same rule (`notify.Classify`); the TUI and Web still route and count every `attention` frame for history and unread; the Telegram bot sends its own event message only from `attention_toast`, titled by `attention_title`. No surface keeps an event-type selection of its own. Its `attention_notification` also carries `line`, the one-line toast text the TUI and Web event toasts show: the subject's label, the need its class names, and the next command (`notify.Presentation`).

### State announcement withdrawal

`notify.FrameStateToast` serves live-only toast keys, tone, existing delivery
duration and withdrawal keys through `api/sse.go`. Clients do not infer
departure from an operator press: committed state/condition events decide.
Web forwards the keys through `hd-alert-withdraw` to remove visible and held
toasts with the existing focus restoration; TUI removes its keyed Textual
notification without an alert dismissal. Attention selection and stored event
history are unchanged. See WF.md, **State announcement toasts**.

### Attention carriers

One row per class. An occurrence that records several events has one
carrier; the third column names the events it records that are not selected,
and the last whether its carriers still raise an event toast.
`TestAttentionSelectionDoc` (`server/internal/notify`) holds the code spans of
this table to the selection's cases in both directions: the classes, each
carrying event type, the field it carries (`field`) or the values a field
takes (`field=value`), the events not selected, and the event toast column's
`yes`, `no` or the carriers that toast. The words between them are
explanation.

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

Two desktop toasts are sent by the sites that know what happened rather than selected from an event, so the table does not carry them. The workstream creation-failed toast is retired: a provisioning failure leaves a standing `provision_error` or `baseline_failures`, whose alert announces it. The suggestion-reverted notice (`notify.SuggestionReverted`) is kept: a suggestion released back to available after its planning failed leaves no standing error, so no alert carries it.

A `run_complete` is read by the status before any `; ` note. An external merge recorded `status=merged` only from this selection on; its earlier rows recorded `ready_to_merge` and read as `awaiting_approval` in event history.

A toast announces an attention event; it is never the only route to the message. The event stays in the project's event reads, and the entity screen's standing records and `available_actions` are unchanged and are not duplicated by a toast.

`GET /events`, `GET /stories/{id}/events` and `GET /workstreams/{id}/events` take `attention=true` to serve only the events that read would serve with `attention` true, newest first. The filter is this selection, applied on read (`attentionEventPage` in `server/internal/api`), not a stored column or a second copy of the rule. `limit`, `event_type` and the story read's `since` keep their meaning, and `limit` counts matching events: the server walks the scope in keyset batches until it has enough, so a short page is the whole of the scope. The walk is bounded by `attentionScanBudget` scanned rows; when it reaches the bound with rows left in the scope (a one-row probe tells), or the request is cancelled, the read fails with an `events.attention.scan_bound` Diagnostic naming the narrowing parameters, never a partial page. Without the parameter the reads are unchanged. When older matches exist beyond `limit`, an `attention=true` page carries the `X-Hashd-Next-Cursor` response header, the id of the page's oldest event, and the body stays the plain array; the client sends it back as `cursor=<event id>` for the matches strictly older than that event in `(created_at DESC, id DESC)` order, under the same `limit`, `event_type` and `since`. The header is absent on the last page and on every read without `attention=true`. Each unusable cursor gets a 400 Diagnostic naming the parameter, never the newest page: a cursor that names no event in the project (`events.cursor.not_found`), an event outside the story or workstream the path names (`events.cursor.out_of_scope`), an event of that scope the read does not serve because it is not an attention event or not of the requested `event_type` (`events.cursor.not_selected`; the header only ever names a served event), or a cursor sent without `attention=true` (`events.cursor.requires_attention`).

The TUI's history screen (`hashd_tui/watch/history.py`) lists the current project's attention events from `GET /events?attention=true`, newest first: each row's `created_at`, its entity (`workstream_id` or `story_id`, empty for a project-level event) and its content. Nothing in the TUI opens it at present: it has no key, and the command palette has no entry for it. While the last page returned `X-Hashd-Next-Cursor` the screen says older important events exist and `o` loads the next page with that cursor, so it never presents a page as the whole list while a cursor is outstanding. Rows are keyed by event id, so a reread or a loaded page never shows an event twice. Enter opens the event from `GET /events/{id}`: its `diagnostic` when it carries one, else its content and data, with `s` and `w` opening the story or workstream it names. History only reads; it records no event and makes no transition.

On Web, the dashboard Activity panel's "view full event log" footer opens the history page at `/ui/history/{project}` (`page_history.templ`). It lists the same read, `GET /events?attention=true` through `hclient.ListProjectAttentionEvents`, newest first: each row's time, entity and content, keyed by event id in the DOM. While the last page returned `X-Hashd-Next-Cursor` the list ends in a row saying older important events exist, whose load-older control fetches `/ui/history/{project}/older?cursor=<id>` and replaces that row with the next page's rows and a load-older row of its own; the row is gone once a read returns no cursor. Each page holds only events strictly older than the cursor, so appending never repeats an event. A failed older read keeps the rows shown and puts its Diagnostic and a retry for the same cursor in the row's place. A row opens `/ui/history/{project}/events/{id}` from `GET /events/{id}`: its `diagnostic` when it carries one, else its content and data, with links to the story and workstream it names. Live insert rides the existing stream, with no polling and no new transport: `events.js` dispatches each live `hd:attention` frame on `<body>` beside raising its toast (leader and follower tabs alike; `FORWARD` stays the refresh-trigger list), and the page head refetches `/ui/history/{project}/newest?since=<id>` on that, on `timeline_entry`, on `hd:reconnect` and when `events.js` reports the stream live (`hd:connection`), `since` being the highest event id shown; the last covers an event committed between the page's render and its subscription, which no frame announces. The server merges by event id: ids follow insertion but `POST /events` accepts a caller's `created_at`, so when the fresh newest page holds any row shown, each row above `since` is inserted where the page places it; when it does not, the fresh page and its cursor replace the list rather than present a gap as complete. A failed refetch keeps the rows shown and puts its Diagnostic in the head. Every history route is a GET to hashd-server and makes no mutation.

Both clients mark unread history on the entry point, client-side only: nothing is sent to the server, and toast dismissal, expiry and eviction never mark anything read. The TUI counts in session memory (below). Web keeps two ids per project in `localStorage` (`static/history-seen.js`): `hd-history-seen:<project>`, the newest attention event the history page has shown, and `hd-history-latest:<project>`, the newest any page in the browser has rendered. Event ids only increase, so neither value ever moves backwards: every write goes through one guard that refuses a smaller id (`""`, no attention event yet, reads as 0), whatever triggers it -- a page load, a live swap, an `hd:attention` frame or another tab's storage event -- so a stale tab cannot undo what a newer one stored. The history page advances both to its newest row on open and after every live insert; when its read fails it advances seen to latest, marking read everything the browser had been shown, and covers the events live frames announced: each `hd:attention` frame carries its event's `timestamp` (the row's `created_at`, which a `timeline_entry` frame names `created_at`), the newest kept as `hd-history-framed:<project>`, and the failed opening stores it as `hd-history-covered:<project>`. Timestamps are compared as the stored text the events list orders by, never parsed. The failed page also renders the highest event id the plain feed read (`GET /events`) serves, stored with the cover as `hd-history-bound:<project>`; ids follow insertion order, so every event recorded after the opening has a larger one, whether or not any page heard its frame (with no bound, the opening covers nothing). A later read whose newest event has exactly the cover's `created_at` and an id within the bound stores its id as seen, so the clearing outlasts a reload, ties with already-seen or other covered events included; an event recorded after the opening stays unread. Each history page load also writes a unique `hd-history-opened:<project>`, which other tabs hear even when seen did not move. The dashboard Activity footer carries the project's newest attention id and its `created_at` (`GET /events?attention=true&limit=1`) and shows an unread marker while it is greater than seen. With nothing stored, its id is the baseline, so a new browser starts with nothing unread; a project with no attention event yet stores `""` (with no Activity rows the entry point renders hidden, id only), so its first event shows unread, while a failed read with no id carried stores nothing. A failed newest-id read adds "unread status unavailable" with its reason and is compared as the last id the footer carried. The dashboard's live refetch includes `hd:attention` and the stream going live, so the marker follows new events without a reload. A live `hd:attention` frame for the project also shows the marker until the history is next opened or seen advances in another tab, since it proves a newer event arrived even if the reread fails (the frame carries the event's `project`; an engine incident's is empty and counts for nothing). Engine incidents stay out of both, for the reason given below.

A live SSE frame with `attention` true goes to every history screen open on the screen stack (`WatchApp._route_attention_event`, beside the toast dispatch). A bus frame carries no events row id, so each screen rereads the newest page, which replaces the rows held, keyed by id; the emitter wrote the row before it published the frame, so the reread finds it; a row recorded with an earlier `created_at` can sort behind the reread, so the rows past it are unverified and the reread's cursor offers them again rather than present the list as complete, and a frame that lands while a read is out rereads after it. With no history open, the frame counts as unread for its own project (the frame's `project`, so one queued across a project switch counts for the project it came from), and no footer shows the count. Engine incidents are system-scoped and outside project history: an `engine_degraded` frame has no project, and its row is recorded only in the ops-root events store, while history reads the project database (`GET /events?attention=true`), so the frame is neither routed to history nor counted as unread. Its standing records are the footer's engine-degraded status (the live `/status` flag), the `/status` incident trail and `hashd doctor`. The footer shows the whole status -- server and engine -- within its two lines: where it does not fit beside every binding, droppable entries give way first, then bindings from the end of the rows (navigation before verbs), never the help key, whose screen lists every key. Every footer lays out again on resize. Opening history clears the current project's count; frames that arrive while it is open are shown, not counted. The count is in-memory and session-only: nothing is sent to the server or persisted, and toast dismissal, expiry and eviction never change it. No timer or poll drives any of this.

### Toasts

In the TUI, `WatchApp.notify` is the only place that sets a toast's lifetime, and it sets it from severity alone: `error` stays until dismissed, `warning` lasts 10s, `information` lasts 5s. A caller's `timeout` is ignored. The App-level `W` key dismisses the newest toast showing; no screen binds it, and every screen's help lists it. Dismissing makes no request: a toast is client-local, so closing one changes no server state.

On Web, `ToastHost` (`static/toast.js`) shows at most `MAX_TOASTS` = 4 toasts, and a newly raised toast is always shown. A raise's own duration wins, as a timed alert toast's does; otherwise `danger` and `warning` toasts are sticky (duration 0), and `success` and `info` expire on the Go `toastToneDuration` table. When a raise takes the stack past 4, the oldest visible non-sticky toast is dismissed; only when every other visible toast is sticky is the oldest sticky one moved to a held list instead. Held toasts are never dropped, have no count limit, and the host shows their count; non-sticky toasts are never held. Dismissing a visible toast (click, Escape, expiry) restores the most recently held toast (LIFO), in raise order. Escape dismisses the newest visible toast; a held toast is not reachable until restored. Dismissing makes no request, and a full-page navigation drops every toast.

A failed operator action takes its toast severity from the server's answer, through the tone contract's `action_response` domain, never from the call site: `refused` → `warning` (409 Conflict: a guard or precondition declined the action), `failed` → `danger` (any other 4xx, 5xx, unreachable server, unexpected client error). `danger` is `error` in the TUI. The TUI maps a token to a toast severity through one table (`hashd_tui/tone_style.py`), shared with the attention toasts.

Attention toasts (the live toasts for frames the server marks `attention_toast`) take their tone from the contract too, in both clients, with no local choice: each event from its `event_type` (or the domain of the value it announces, such as a stage or story status), and `operation_result` from its outcome through the `operation_outcome` domain -- `failed` and `declined` → `danger`, `blocked` → `warning`, `succeeded` → `success`, `code_change` → `neutral`. A selected event the client has no wording for takes its `event_type`'s tone.

The Arc proposal workspace's refused or unknown outcome notice is not a toast but follows the same rule in both clients: it survives the workspace's background re-reads and clears only when (1) the operator sends another workspace mutation, or (2) a re-read shows a different operation state -- a different operation `created_at` or a different `phase`. A re-read that could not read the story shows no state to compare, so the notice stays; leaving the workspace drops it. The TUI compares `_operation_state` (`hashd_tui/watch/arc_proposal_workspace.py`). On Web, `arcProposalRoot` carries the read's `created_at` and `phase` as data attributes (neither when the read failed), and `arcWorkspace` (`static/arc-workspace.js`) puts the outcome its mutation answer brought back into each same-state re-read, under a stable id so the morph keeps the node and its focus.

## Health and readiness probes

`GET /livez` and `GET /readyz` are public in both solo and team modes:
`AuthMiddleware` (`server/internal/api/auth.go`, `probePaths`) admits them
without checking any credential (any supplied `Authorization` header is ignored
so no identity or principal is attached), and both operations carry `MarkPublic`
to clear the OpenAPI security requirement. Both probes also bypass synchronous
access logging (`AccessLogMiddleware`), and `/readyz` logs failure diagnostics
asynchronously so stalled log writes cannot push a response past its bound.

Because `hashd-server` serves exclusively over TLS (`ServeTLS`) and requires
HTTP/2 (`requireHTTP2`), probe clients must use HTTPS with HTTP/2 and follow
the existing loopback trust policy: verify the server certificate against the
installation's persisted CA (`$HASHD_OPS_ROOT/tls/ca.crt`, whose automatic
serving certificate always covers `localhost`, `127.0.0.1`, and `::1`) or the
system trust store for a supplied certificate, never skipping TLS verification.

`GET /health` is unchanged: it stays the version and contract-metadata read for
clients and the restart supervisor (`status`, `version`, `schema_version`,
`go_version`, `events_contract_hash`, and self-dial fields), and still requires
a bearer token in team mode (loopback included).

- **`GET /livez`** (`server/internal/api/server.go`): answers HTTP 200
  `{"status": "ok"}` while touching no dependency. It tells orchestrators only
  whether the server process is alive and serving HTTPS over HTTP/2.
- **`GET /readyz`** (`server/internal/api/readiness.go`): runs four bounded
  checks concurrently and answers HTTP 200 `{"status": "ok"}` only when every
  check passes:
  1. **System DB**: a file-touching SQLite read (`SELECT 1 FROM sqlite_master LIMIT 1`)
     against `Server.AuthDB`.
  2. **Already-open project DBs only**: the same file-touching read against each
     handle currently open in `db.Pool` (`OpenProjects`); it never opens
     unopened project databases.
  3. **Workflow engine**: Temporal frontend reachability through the server's
     cached probe (`Server.temporalReachable`, which deliberately opens no
     engine-health incident) plus confirming `EngineHealth.OpenIncident()`
     reports no open engine-health incident.
  4. **Ops root**: independent create/write/close/remove writability and
     `statfs` free-space checks against `Server.OpsDir` and the fixed 512 MiB
     floor (`readinessOpsMinFreeBytes`, declared once in server code rather
     than as a configuration key), reporting both codes when both fail.

`/readyz` deliberately does not check forges, trackers, connectors, LLM
providers, or unopened project databases, so an upstream outage or an inactive
project does not take the server out of service.

When any check fails or exceeds its bound, `/readyz` returns HTTP 503 with
`{"status": "not_ready", "failures": [{"code": ..., "cause": ...}]}`, carrying
only each failed check's catalogued `code` and catalogue `cause` from the
[Failure catalogue](#failure-catalogue). Because `/readyz` is unauthenticated
in team mode, the 503 body never includes raw error text, filesystem paths, or
project names; those details are written only to the server log.

The five readiness codes (all `ClassWaiting`, `PolicyNone` in
`server/internal/failure/catalogue.go`):

- `readiness.system_db_unavailable`
- `readiness.project_db_unavailable`
- `readiness.engine_unavailable`
- `readiness.ops_not_writable`
- `readiness.ops_disk_low`

The container `HEALTHCHECK` in `Dockerfile` probes
`https://127.0.0.1:1337/readyz` over HTTP/2 with
`--cacert "${HASHD_OPS_ROOT:-/var/lib/hashd}/tls/ca.crt"` and treats only HTTP
200 as healthy.

## Project visibility

In team mode, projects are open by default. A private project is visible only to
its direct users, users in its assigned teams, and server owners/admins. Only
owners/admins change visibility, grants, or teams. Solo ignores visibility and
serves no visibility controls. Teams are named user lists; grants are managed
from the project side, with no project roles or nested teams.

The system database stores visibility and membership beside user identity;
missing visibility rows mean open. `project_visibility.go` supplies the shared
read/delivery predicate and checks addressed requests before ownership or runner
forwarding. Inaccessible projects return 404. Collection reads (including cost,
Fleet counts, code-map discovery and restart inventories) omit hidden projects;
alerts are filtered on creation and read, and event streams recheck delivery.
Project-scoped chat and log streams stop writing after access is removed.
Existing scoped run/runner/service credentials retain their protocol scope.

`/projects/{name}/access` and `/projects/{name}/members/{kind}/{member}` manage
project visibility and direct grants; `/teams` and `/teams/{name}/members/{user}`
manage the shared rosters. Reads serve descriptions, choices and available
methods through `ActionAvailability`; clients do not infer membership or roles.
No visibility changes alter repository credentials or forge permissions.

## User removal

`DELETE /users/{email}` (`server/internal/api/users.go`) removes a user; `hashd admin user remove` is its CLI client. It is authorized by `serverAdministrator` (`server/internal/api/admin_guard.go`), the same check restart holds and central configuration use: any caller in solo mode, an owner or admin in team mode. The email is trimmed and matched ignoring case by `UserByEmailFold` (`server/internal/db/user_email.go`), the one lookup of an existing user by email that the invite and the host-local `hashd admin user` commands also use, because company sign-in matches an email that way and `users.email` is unique only case-sensitively; more than one match is refused (`users.email_ambiguous`, `admin.user.email_ambiguous` in the CLI), and an unknown email is a 404 with the nearest registered email as a did-you-mean. The server owner cannot be removed, and removing a user who is already removed succeeds as a no-op (`already_removed`). `GET /users` lists every user to any signed-in caller; for a server administrator, by the same `serverAdministrator` decision, each row also carries its `email`, its `status` (`identity.UserState`: `active`, `invited` or `invitation_expired`, from the stored status and setup key; `hashd admin user list` uses the same function), `invitation_expires_at` while invited, and its offers in `available_actions`: `remove_user`, absent on the owner; `invite_user` (Reinvite) on an invited or expired row, from `invitationOffer` (`server/internal/api/network.go`), the one decision Network's `invite` row also asks, so a row offers an invitation exactly where Network does, unavailable with the license's reason while it is lapsed. A removed user's row keeps only the three fields everyone gets, so names still resolve; the lists people read, the Web's Settings > Users section, the TUI's Settings > Users screen and `hashd admin user list`, leave removed users out. The Web and the TUI's Settings > Users screen show Remove and Reinvite only where a row carries that offer.

Removal is a soft delete. The users row is kept with its id, email and display name and its status set to `removed`, so ids are never reused and every record of the person's work stays attributed to them: stories and other attributed project rows keep their `user_id`; workstream reads derive it from their story. One transaction on the system DB marks the user removed first, which takes SQLite's write lock before the browser connections are read, and then deletes their auth tokens, Telegram tokens included, their forge tokens, their agent credentials with those credentials' usage-limit marks, and their connector accounts, and revokes their sign-ins through the credential core's owner revocation (`ssocred.Core.Revoke`, on the removal's transaction): their sealed token cache, every credential binding and every account record, leaving the revoked-cache marker. The revocation contacts no provider; hashd forgets the grants, it does not revoke them at Entra. It runs whether or not the core was built, since it writes only through the transaction. Marking the user also clears their password hash, setup key and Telegram binding. Their browser connections are revoked (`revoked = 1`) through the browser store's revocation query and kept, so captures keep their connection and a revoked pairing token cannot be redeemed again. Pairing inserts a connection only when its owner is not removed, checked in the insert statement itself, so a pairing that races removal either lands before it and is revoked with the rest, or lands after it and inserts nothing. Any failed write rolls the whole removal back. Every delete matches `user_id` exactly, so rows with no owner (`user_id` NULL) are untouched.

After the transaction commits, and never before, the server drops the core's in-memory state for the user's sign-ins and withdraws their account alerts, a reconcile over that owner's account items observing nothing, under the account-alert serialization; the evaluation the core's change hook queues finds the user removed and withdraws nothing more. It then closes the live browser-extension sockets on the connections it revoked (`browserfeedback.Store.Disconnect`, the relay step `Revoke` takes after its own write) and discards the user's pending Telegram pairing codes. A code redeemed between the commit and the discard is still refused: `POST /telegram/bindings` reads the user inside its own transaction and refuses a removed one (`telegram.binding.user_removed`) without writing a binding or token.

A removed user cannot sign in by password, setup key or Telegram pairing. Password login requires an `active` user, and `RedeemSetupKey` never matches a removed row, so a setup key left on one cannot set them back to `active`. The host-local admin commands refuse them too: `hashd admin user token` and `reset-key` refuse a removed user before minting a token or issuing a key, and `SetUserSetupKey` never matches a removed row, so a `reset-key` racing removal stores no key and reports the same refusal. `hashd admin user add` takes a case variant of an existing email as that user, so it adds no second row: it meets the duplicate refusal, or for a removed user refuses the email as belonging to them. Each of these refusals names `hashd invite <email>`.

A removed user cannot be assigned work. The story owner write (`UpdateStoryOwner` in `server/internal/api/mutations_ownership.go`) refuses a removed user with a 409 (`ownership.user_removed`) inside the write's transaction, so assignment, grab, acceptance and draft approval share the refusal and nothing commits. The user row and the owner column sit in different databases, so an in-process lock (`userRemovalMu`) orders the two: an owner write holds it shared from the status check through its commit, and removal holds it exclusively through its commit, so a removal never lands between a write's check and its commit. A removed user's browser captures are kept but no longer delivered: claiming one and the final check before its chat message is inserted both refuse a revoked connection or a removed owner, and both connection revocation routes take `userRemovalMu` exclusively, so no revocation lands between that check and the message commit. Items the user already owned keep that owner; removal reassigns nothing.

A removed user is shown everywhere as their display name followed by " (removed)", never as "unknown" or "user #N". On the server, `ownerDisplay` (`server/internal/api/ownership_guard.go`) is the one rendering: it backs the owner fields of workstream, story, dashboard and in-flight reads, ownership-guard refusals, workstream pause holders, ruling and guidance authors, and the author name on fallback-posted story notes. The TUI and web, which resolve decider and requester names from `GET /users`, add the same marker for a row marked `removed`. "user #N" remains only for an id the store cannot resolve.

Removal does not stop running work. A run that started before removal re-creates no credential row: its write-backs (the rotated-secret re-seal, the credential health update and the usage-limit mark) only update an existing credential row and find none. Open event, run-log and chat streams are not cut; the deleted token they authenticated with is refused when they reconnect. The user's agent homes are cleared by the existing post-run and startup clearing.

An invitation of a removed user's email (`CreateJoinLink`, kind `invite`) brings them back on their own row. Removal keeps the row's role and its project and team grants (`project_access_users`, `access_team_users`; the reads hide them only while the user is removed), so they apply again. The user comes back `pending` with a fresh setup key, not `active`: removal deleted every way of signing in, so the person must redeem the new link. It takes a seat, as inviting a new email does. The email lookup (`UserByEmailFold`), the seat count, the deletion of the user's auth tokens and MCP authorization codes, and the flip (`ReturnRemovedUser`, `WHERE status = 'removed'`) are one write under `userRemovalMu`. The deletions are needed because `GetAuthTokenByHash` neutralises a token minted in a race with removal only while its owner is `removed`, and removal itself never deleted MCP codes; once the status leaves `removed` they would authenticate again. A key or join link issued before the removal still cannot bring the user back: `MarkUserRemoved` cleared the key, and the flip writes a new one. Only an active user holds or gets a credential. Every credential writer checks the owner's status in its own statement (`u.status <> 'active'` refuses): `InsertUserAuthToken`, `InsertBrowserConnection`, `InsertForgeToken`, `InsertForgeSSHKey`, `InsertConnectorAccount`, `InsertAgentCredential`, `UpsertSSOTokenCache`, `UpsertSSOCredentialBinding`, `UpsertSSOSignIn`, `UpsertSSOLoginBinding`. So do the credential core's `refuseRemoved`, Telegram and Slack pairing, and password login's write, and `GetAuthTokenByHash` matches no token whose owner is not active. A request authenticated before a removal that finishes after the user returned as `pending` therefore stores nothing usable. Runners, MCP authorization and assistant pairing already required `active`, and join redemption activates before it mints. Company sign-in of an invited user activates first (`ActivateInvitedUser`) and binds after, in one write.

Decision: a user whose company sign-in the directory ended can be invited again, and the invitation keeps that refusal. The owner revocation keeps a `revoked` company sign-in binding (below), so the `auth_tokens` trigger refuses the returned user any token until they sign in with that company account again; the invitation never clears it. Refusing the invitation instead would lock the person out for good: the revoked binding ties their company account to the removed row, so no path would ever give that company account a user again. Inviting lets an administrator bring the person back while the directory still decides whether they may sign in.

## Agent credentials and auth preflight

Remote runner assignments receive the ladder's inputs: the owner's registration (a proxy sign-in with no secret, a push sign-in access-only) and every shared key the ladder can select, in ladder order, as non-secret identity; the runner walks the same ladder a server-local launch walks, probing the owner's harness login in its own home. A shared rung gives the agent a loopback forwarder address and placeholder key, and each request through the assignment's agent proxy reads the shared key on the server and sends it upstream in the declared API-key header form. The forwarder pins the rung its launch selected, and the server authorizes the request against that rung; health reports name the same rung, and usage limits are recorded only on a subject the attempt's ladder could have produced. Each upstream response identifies the registration it used to the runner's forwarder, which observes it before removing that metadata from the agent's response; health and limit writebacks therefore follow replacement keys within the selected rung.

Every launch picks its account by one ladder, on the server host and on any runner, in solo and team mode: the owner's (or requester's) sign-in on the launching machine first, then the project key, then the team key, then the existing sign-in refusal. The owner rung is the personal registration and harness-login policy below: a live registered credential stands in for the harness-login probe, a manual one is ignored, a sign-in probe that could not answer refuses at once and never falls through to a shared key, and a dead registration or a signed-out login moves on to the shared rungs. A shared rung is skipped, never refused, when its key is missing or dead or the agent's API-key proxy form does not cover the launch's stage transports. In solo mode the host-environment fallback and a profiled agent's project credential variable stay, but only after both shared keys were found unavailable, so a registered key is never skipped in favour of an unverified host login. The `agents.credential_source` setting that used to pick one scope for all of a project's runs is removed; a forward migration clears stored copies, and the runs that setting used to send through a shared key now use the owner's sign-in wherever the owner has one.

Before dispatch the server can answer the same ladder for a runner without contacting it. `credinject.Service.RunnerSignIn` walks `credentialFor` as `Check` does (nothing launched, materialized or refreshed), with one substitution: the owner's-own-sign-in rung is not probed but answered from the runner's stored login observation for the story owner and agent (`runners.login_observations`), which the caller reassesses with `credinject.ReassessLoginExpiry` first. A recorded `signed_in` or `close_to_expiry` is usable. A recorded `signed_out` (an expired login included), `unreadable` or `unsupported` is a sign-out carrying the record's reason: the ladder continues to the shared keys and solo's host and project-environment fallbacks exactly as a launch would, and refuses only when none answers, with the sign-in Diagnostic naming the runner and the recorded reason. A live registration, a shared key covering the stage transports, an agent hashd keeps no credential for, and solo's fallbacks are usable as the ladder already decides, and a dead registration with no shared key refuses whatever the record says. With no record, or one that says `unknown`, the verdict is undetermined: the work goes ahead and the runner's own preflight decides. `hashd run` (`POST /stories/{id}/run`) asks it for every runner, local and remote alike, through `refuseRunnerSignIn` (`server/internal/api/runner_signin_gate.go`) for each agent the project assigns, after the offline check for a placed story and right after runner choice for an unplaced one, before a workstream is claimed, provisioned or dispatched; a refusal is 409 with preflight's credential Diagnostic and the `hashd story runner set` step that moves the story to another runner. `hashd story edit` (`POST /stories/{id}/edit`), `hashd story answer` (`POST /stories/{id}/answer`) and the edit that a story round's final individual answer resumes are refused the same way, through `editPlacement`, for the one agent the `pm_edit` stage launches. The check runs right after the story is placed (a runner chosen there stays) and before the edit is dispatched. No edit starts, pending clarifications are neither superseded nor answered, and the story stage does not change. The 409 carries the same Diagnostic and move-story step. For the final-answer resume the saved answer stays, and the refusal says to retry with `hashd story edit` once the sign-in is fixed, which renders the saved answers. Plan, clarify, split, criterion return, AC amendment and Arc proposal dispatches share `planningPlacement` without this check.

`hashd status` (`GET /status`) reports the same verdict as warnings, from stored records only, and never refuses. It takes an optional `project` query parameter; the CLI sends the selected project when there is one (`--project`, the current project, `HASHD_PROJECT`, or the only configured project on a local server). A given project passes the shared project-visibility check (`requireProjectVisibility`), and a project the caller cannot view fails the request; nothing else does. For the caller (`ResolveActingUserID`; an unconfigured identity gets no warnings), status takes the project's assigned agents (`preflight.ReadAssignedAgentStages`), or the server's default stage agents with no project, and every non-revoked runner whose Fleet login owners (`RunnerLoginOwners`, read in one `AuthReadSnapshot`) include the caller, local and remote alike. Each owner-login refusal (`credential_source` `harness_login`) is one warning per runner and agent: the verdict's own Diagnostic, naming the runner, the agent, the recorded reason and the sign-in step. A refusal from an earlier rung, such as a dead registration, holds on every runner and is reported once for its agent. No runner is contacted, so no record or an `unknown` one warns nothing; a read error is logged and skipped. The CLI renders each warning in full, in server order, under the Health line after any refresh problems; with none, its output is unchanged.

Shared keys reach runs only through the agent's declared API-key proxy: the run gets a loopback forwarder and a placeholder key, every other declared credential variable is cleared, and no owner credential file is materialized. Claude and Codex declare an API-key proxy. Claude's upstream is fixed to https://api.anthropic.com, its base URL is the forwarder's origin, and the key is sent in `x-api-key`. Codex's upstream is fixed to https://api.openai.com, its base URL is the forwarder's origin with the `/v1` prefix Codex appends its request paths to, and the key is sent as `Authorization: Bearer <key>`; a provider or `base_url` set in a Codex `config.toml` does not apply to shared-key runs. An agent without an API-key proxy form, or a launch path its proxy cannot hold to the shared key (Codex's app-server chat transport), is never selected on a shared rung: the ladder answers with the next rung or, when nothing else answers, the sign-in refusal. The existing local proxy wiring resolves the selected shared registration anew for each upstream request. Completion health and usage-limit subjects identify the shared registration; credential provenance records project (with its name) or server, while work ownership, cost, usage, and lineage attribution continue to identify the work owner.

Agent authentication preflight delegates to the agent CLI's own status command. New agents declare `verify_auth` in `server/internal/config/defaults.yaml`; exit 0 means authenticated, non-zero means unauthenticated. If an agent has no reliable auth-status verb, omit `verify_auth` and skip preflight auth guessing rather than inspecting private credential files.

`credentials` is reserved and cannot name an agent. `GET /agents/credentials` lists the caller's registered credentials, each push sign-in with its sign-in `mode`, and `modes`: every sign-in agent's mode with its label and the modes it takes now; it is registered before per-agent routes. `PUT` and `DELETE /agents/{agent}/credentials` manage an agent's credential, and `PUT /agents/{agent}/mode` sets its sign-in mode on the sign-in the server keeps.

Fleet dispatches `POST /agents/{agent}/login` with `runner_id` and completes a
paste-code flow with `POST /agents/{agent}/login/complete` (`runner_id`,
`sign_in_id`, `code`). `GET /agents/{agent}/login` serves the runner observation,
available actions and the caller's transient attempt. Only the caller can start
or see their sign-in challenge; administrator metadata visibility does not grant
sign-in authority for another owner. A signed-in observation names the provider
account (`account`, the agent's declared `login_identity` email); the read sends
it only to the login's own owner (`ownAccountOnly`), so Fleet shows nobody's
provider email, and the Web's Account > Agent access and the TUI show your own. The runner uses the existing paired request
transport and #2905's login-home/environment helpers. Interactive sign-in is an
operator-approved exception to the Temporal rule (2026-11-01): it cannot resume,
so durability buys nothing. The attempt ends with its connection or the fixed
five-minute deadline; a new press supersedes it. Partial login files stay in a
temporary home, removed after process-group cleanup; only a confirmed login is
promoted. Progress wakes the existing check-in, which emits `runner_changed`.
Fleet's sign-out is `DELETE /agents/{agent}/login` with a required `runner_id`
(ID or unique name, through `ReadRunner`); the owner is the acting identity
alone. It forwards one `sign_out` action over the same path
(`authorizeRunnerLogin`, `forwardRunnerLogin`), and the runner runs the agent's
declared `logout_args` in that owner's login folder, as one attempt in the same
record (`runnerconnect.loginAttempts`), so `GET /agents/{agent}/login` serves
its progress, outcome and Diagnostic. One check, `runnerLoginActionAvailable`,
gates both the served `sign_in`/`sign_out` actions; the read also withholds
`sign_out` for a stale or unreadable observation and a running attempt, and the
DELETE dispatches only when that same read offers it. The runner's admission
under its attempt lock stays authoritative against a race. It never touches a
registered credential; one that runs still receive (`credinject.RunsReceive`,
the launch policy's own rule) is named in the read's one-line `notice` with
`hashd agents logout <agent>`. A lost mutation reply, or a connection lost
after sending, answers 503 for a read to settle, and nothing repeats the
mutation.
The runner's login entry (`runners.login_observations`, the owner's record the
pre-dispatch check reads) is written by `recordRunnerLogin` from every runner
answer the server sees for it: each `GET /agents/{agent}/login?runner_id=` read
(`observeRunnerLogin`), and each sign-in, complete-sign-in and sign-out reply,
recorded for the acting owner and agent on that runner. The runner reads the
login (`credinject.ObserveLocalLogin`) for a mutation reply only once its
attempt has ended; until then the reply says `unknown`, which the server never
records (`recordRunnerLoginReply`), so a recorded refusal stands while an
attempt runs. When an attempt ends the runner reads the login and delivers the
reading on the check-in that end wakes (`POST /runner/check-in`, body
`logins`), which records it in the check-in's transaction
(`api.RecordRunnerLogins`), so the finished state is recorded whether or not
anyone reads Fleet again. The runner keeps an undelivered reading across its
connections, so a check-in that fails, or a stream that ends first, leaves it
for the next check-in, a new connection's first included. Every entry is dated
by the runner's `observed_at`, and an observation older than the recorded one,
to the nanosecond, never replaces it. `hashd agents login`
and `hashd agents logout` (an already signed-out logout included), on the
server's local runner or a paired one, end with that same `?runner_id=` read
(the local runner, or the paired runner's own ID), so the command records what
the runner now reports; a read that fails or finds the runner unavailable is
reported as a Diagnostic, never as a refreshed record. On a paired runner with
no hashd connection of the person's own, the command does not read through the
default server and fails with that Diagnostic, naming Fleet as the step that
refreshes the record. A later successful sign-in thus replaces a recorded
refusal.
A runner's own sign-in refusal is recorded the same way. When a run's
preflight fails, or an edit's `pm_edit` launch is refused or fails, because the
runner refused the story owner's own sign-in there (the
`credinject.credential_missing` refusal, or a launch classified
`agent_needs_login`, whose `credential_source` is `harness_login`), the server
records that runner's entry for the owner and agent as `signed_out`, with the
refusal's title as its reason and dated when the runner observed it (the
`observed_at` that `agents.SignInDiagnostic` stamps), so a refusal landing
after a newer reading of that login (a sign-in since) does not replace it,
where it lands the failure:
`RunnerWriteResult` and `RunnerNotifyRunOutcome` for the run's failed
preflight, for every such refusal among preflight's problems (the leading
Diagnostic and each of its `additional_problems`, whichever problem leads),
and `EditFinalizeFailure` for the edit, all through
`api.Server.RunnerSignInRefused`. pm's rebuilt `agent_auth` failure carries the
refusal's `agent`, `runner_id`, `owner_id`, `credential_source` and
`observed_at` in its Data for this, and a launch that found the agent needs a
login is that sign-in's Diagnostic, naming the runner and its sign-in
recovery; the runner's checks are unchanged. A recorded refusal among
preflight's `additional_problems` is also kept whole in the failure's
`related`, so the failure renders its runner and sign-in recovery whichever
problem leads. The next `hashd run` or edit for
that owner and agent on that runner is then refused before dispatch. A refusal
from an earlier rung of the ladder (a dead registration,
`credinject.credential_dead`) records nothing and is surfaced unchanged. For a
recorded refusal the surfaced failure also names the `hashd story runner set`
step that moves the story to another runner once, after the failure's existing
help: on the run's `run_failed` payload (its Diagnostic and next steps) and on
the failed preflight stage's Diagnostic that the retained standing error
reads, and in the edit's failure Diagnostic. A record
write that fails is logged, and the failure lands without it.


Team-server runs act as the linked story owner: users register their own agent credentials (`hashd agents login <agent>`), stored sealed in `agent_credentials` on the system DB (`server/internal/agentcred`), and `server/internal/credinject` injects them into agent subprocesses via the `agents.CredentialInjector` hook in `RunStageWithOptions`. The Web Agent logins page (settings, account scope) leads each row with the agent's own sign-in, read per agent from `GET /agents/{agent}/login`: whether the user is signed in, which login runs use, and the `hashd agents login <agent>` command; registering a credential there is the fallback. For a push or proxy sign-in it shows the `hashd agents login <agent> --push` (or `--proxy`) command to run on the person's own computer, with a copy control, because a browser cannot read a login kept there. The TUI settings modal (`s`) does the same: each agent row leads with the agent's own sign-in, read off the UI thread from `GET /agents/{agent}/login` through `hashd_client.server_client.get_agent_login`, and its credential form (paste or lift) is the fallback. A row whose `GET /agents/{agent}/login` reports `push_login` (the same declaration `agents.AgentPushLogin` reads) offers `p`, which suspends the TUI and runs `hashd agents login <agent> --push` in the foreground; the CLI's own outcome is the report, and the rows are re-read on return. In both, removing a registered credential also runs the agent's own sign-out in that row's login folder on the server machine, through the selected-runner sign-out (DELETE /agents/{agent}/login with the server's local runner_id) after DELETE /agents/{agent}/credentials succeeds, and the removal and the sign-out are reported as two outcomes. Under the ladder's owner rung, policy is registered-credential-wins in both modes; with nothing registered, a claude or codex run uses the owner's own signed-in harness login on the host that runs the agent (`credinject` login folders), and with neither, team mode refuses the run at its preflight stage and at launch. Claude, codex, OpenCode, Copilot, Qwen and Kimi runs are *profiled* (their `agents.<name>.run_home` declaration in `defaults.yaml`, read through `config.AgentRunHome`): every run starts from its own home, `<homes>/<owner>/<agent>/runs/<run>-*/` (0700), where `<homes>` is the one agent-homes store the server shares with its local runner, in that runner's own root (`runnerlayout.AgentHomesRoot` under `runnerlayout.LocalRunnerRoot`, `<ops>-runner`), set as `HOME` (for claude also `CLAUDE_CONFIG_DIR=<home>/.claude`; for OpenCode `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME` inside it, empty `OPENCODE_CONFIG`/`OPENCODE_CONFIG_DIR`, and `OPENCODE_DB` alone in the owner home `<owner>-opencode/`, whose session database is kept; for Copilot empty `GH_CONFIG_DIR` and `XDG_CONFIG_HOME`, its `COPILOT_HOME` being the owner home `<owner>-copilot/`, whose `session-state/` is kept; for Qwen empty `QWEN_RUNTIME_DIR`, `QWEN_CODE_TRUSTED_FOLDERS_PATH`, `QWEN_CODE_MCP_APPROVALS_PATH`, `QWEN_CODE_HOOK_APPROVALS_PATH` and `QWEN_CODE_MEMORY_BASE_DIR`, its `QWEN_HOME` being the owner home `<owner>-qwen/`, whose `projects/*/chats` is kept; for Kimi `KIMI_CODE_HOME` the owner home `<owner>-kimi/`, whose `sessions/` is kept), seeded with a `.gitconfig` holding only the project's `git_name`/`git_email` and `safe.directory` for the worktree, and removed when the run's `Done` fires and at server start. Nothing in the server user's home reaches the run: no agent config, plugins, skills or MCP servers, no `~/.gitconfig`, no `gh` login. A profiled run never uses the host's own agent login, in either mode: with no live registered credential it runs on the owner's own signed-in harness login (claude, codex) when there is one, and otherwise only on a credential variable in the effective launch environment, after project auth-mode filtering and declared-env precedence (`agentAPIKeyEnvVars`, checked through `agents.HasCredentialEnv`), and otherwise refuses with the `credinject.credential_missing` Diagnostic naming `hashd agents login <agent>`. The stage preflight and doctor's agent row ask that policy (`agents.CredentialCheck`, `credinject.Service.Check`) instead of the agent's `verify_auth`, which reads the host login. A project-level run (detect, project describe) uses the credential of the person who asked for it, the server owner on a single-user server. A launch that names nobody is refused before it starts. Single-user host fallback is left only for an agent that is not profiled, and every supported agent is. Credential health lives on the row (`unverified/ok/expired/revoked/conflict/no_entitlement`): the run classifier's auth family marks dead credentials, so the next dispatch fails fast pointing at re-registration. File-kind credentials materialize into refcounted per-user homes under `<homes>` — plaintext exists only while runs hold a reference. A push sign-in is an agent's own login file registered as its subscription (claude, codex: agents declaring `push_login` beside `login_expiry` in `defaults.yaml`). Only the server refreshes it: at a launch, in the runner credentials reply (`runnerAgentCredential`, against the assignment's whole-stage deadline) or the server's own launch (`Service.PushAccess`, against the run's context deadline), `LocalStore.PushAccess` runs the agent's declared refresh protocol on a temporary copy when the access token expires before that deadline, under one lock per (owner, agent), and re-seals the result before it is used. A refresh is a sign-in-again refusal (failure `agent.needs_login`, whose next step signs in again in the owner's chosen delivery) only when the agent's protocol refuses it in its reply -- codex's `account/read` answering with no account, or a reply error the agent classifier reads as an auth refusal -- or when it completes leaving no usable sign-in in the login file (other than claude's unchanged, below). Every other outcome is the server's or the provider's, never `agent.needs_login`, and points at retrying: the agent not starting (not installed: `credinject.push_no_binary`), its output ending before the reply, the deadline or cancellation, an unsuccessful exit, or a reply error naming a network or provider fault, all as `credinject.push_refresh_failed` with the cause kept and, for a fault the classifier recognises, the failure code it maps to (`agent.transient`, `agent.upstream_overloaded`); a credential store or refresh home failing is `credinject.push_refresh_store` or `credinject.push_refresh_home`. The reply is read only for that classification and never kept or reported. A refused server-kept sign-in stands as one critical `agent_sign_in` alert to its owner (team: that owner, none for an unowned credential; solo: the server owner) until a new sign-in, a successful renewal, or removal of the credential or user; it stands against a registration whatever its sign-in mode, manual included, and no mode change ends it: the refusal and its delivery or clear intent commit together, the alert writer consumes the intent in the alert's own transaction (`prepareAgentSignInRefusal`), so a repeat refusal, a restart's replay (`RestoreAccountAlerts`) or a dismissal never raises it twice. It carries the refusal Diagnostic rendered whole and the recovery steps for the owner's current sign-in mode (`credinject.SignInAgainSteps`): `--push` or `--proxy` sign-in for those modes, and for manual, whose stored sign-in a plain `hashd agents login` does not replace, a `--push` sign-in followed by `hashd agents mode <agent> manual`; the alert's action is the first step. Any mode change rewrites the standing alert's steps in place, delivering nothing again and leaving a dismissed alert dismissed, and a restart re-reads each delivered alert from its registration's current mode. Claude's stream-JSON initialize replies `success` whether its refresh was refused or could not reach the provider, so a claude refresh is judged by its login file: emptied is a refusal, left unchanged and expired is a refresh that did not complete (`credinject.push_refresh_failed`). The launch gets an access-only projection: the declared variable (claude's `CLAUDE_CODE_OAUTH_TOKEN`) or the login file with only the declared copy fields (codex), never the refresh token, and nothing is written back. The server also keeps every stored push sign-in renewed whatever its sign-in mode, manual included: `LocalStore.Refresh` is the `agent` participant of the sign-in refresh action, registered at server construction beside the existing credential stores and run by the housekeeping sweep (**Sign-in refresh health reports**). It visits every owner's registrations, unowned ones included, in solo and team mode alike and with no project or run, and under the same (owner, agent) lock renews one only once its declared login expiry has passed, storing the result through `UpdateSecretOf` and projecting nothing: a renewed sign-in reaches a run only through `PushAccess` and `ProxyAccess`, which still keep to the selected mode. A refusal there stands and alerts as above; one sign-in's failure stops no other. There is no new route, worker or timer. A push sign-in's sign-in mode (`agentcred.ConfigDelivery`, consulted only through `credinject.SignInMode` and `IsManual`/`IsProxy`; #2893 step 5) is `manual`, `push` or `proxy`, unset reading as auto, which is push here. Set to manual, the sign-in stays stored and unused: `credentialFor` and the runner credentials reply treat it as nothing registered, so the run takes the owner's own sign-in on its host and the registration never leaves the server. A push sign-in set to `proxy` (only for an agent declaring `proxy:`) reaches its runs by proxy instead: the runner credentials reply carries no secret, and `credinject.Service.Resolve` opens a loopback forwarder (`Service.OpenProxy`; `runnerconnect.OpenLoopbackForward`, shared with the Git transport) and gives the run only its address and a random placeholder in the agent's declared variables. On a runner the forwarder sends each declared path over the paired connection to `POST /runner/assignments/{id}/agent-proxy/{agent}/<path>` (runner-authenticated, `runnerAgentProxyOperation`; served only while the attempt runs, for an agent its stage launches, as `credentialAssignment` and `agentCredentialScope` decide); a launch on the server fronts the same handler in process. `Server.agentProxy` puts `LocalStore.ProxyAccess`'s token on the request -- the push sign-in through the same `PushAccess`, refreshed only once it has expired, since a proxied request needs it only when sent, and taken only while the registration it read still goes by proxy -- strips the run's own credential and cookie headers, merges the declared headers, and streams the provider's answer back unchanged. The materialized credential file is removed when the last reference is released and at server start; codex keeps its `sessions/` directory (the rollouts `codex exec resume` reads); copilot its `session-state/` (what `copilot --resume` reads); qwen each project's `projects/<cwd>/chats/` (what an ACP `session/resume` reads); and kimi its `sessions/` (what `kimi --session` reads) in the owner's home across runs and restarts, and every other agent home is removed whole. With `retention.agent_session_days` (system scope) set to N > 0, each runner's ownership exchange removes the kept sessions nothing has written for N days (`credinject.Service.ExpireSessions`), in the owner home and the owner's sign-in home (`logins/<owner>/<agent>`) alike, skipping a home while a run holds it or any of its owner's run homes is on disk; a run's acquiring and clearing of the home and expiry take the same run-homes lock. A claude run home is removed whole too, after its session files (`.claude/projects/<cwd>/<id>.jsonl`, nothing else) are copied into the owner's `<owner>-claude/projects/`; a resume copies its one session file back into the new run home by id. Startup salvages sessions from abandoned run homes before deleting them; a failed copy retains the source, and an older abandoned session cannot replace a newer saved one. Codex runs always take the owner home as `CODEX_HOME`, whatever the credential method, so their sessions stay there. Claude's project settings source keeps loading (repo `CLAUDE.md`, rules, skills, settings); on a run carrying a registered credential the launch's `--settings` pins above it only what the sign-in needs (`agents.claudeCredentialGuardFor`): the endpoint, and the credential, provider, proxy and CA env variables the run does not set, plus the run's region and model pins. Everything else in the repository's settings applies as the repository set it. No launch is refused over the repository's settings, for any agent: credential helpers, a credential variable the run itself sets, hooks and an unparsable file apply as the agent itself decides. Managed settings are untouched. When hashd injects MCP servers for Claude, it passes `--mcp-config` without `--strict-mcp-config`, so Claude's own MCP discovery stays on; only the `browser_classify` launch keeps an empty strict config (`--mcp-config {"mcpServers":{}} --strict-mcp-config`), and launches with no injected servers pass no MCP flags. The run home removes host-user MCP configuration. When `mcp.project_servers` is on, hashd injects the servers the repository's root `.mcp.json` defines at the story's pinned base commit (`repomcp.Read` in `RunStageWithOptions`): absent, no-servers, and no-pinned-source inject none, while a refused read refuses the launch before the agent starts with no fallback to the working tree, workstream, or branch tip. Servers the harness discovers on its own come from the working tree and its other sources, not the pinned base, and the harness's own precedence decides a shared name. Each attempt's transcript meta records the MCP configuration hashd delivered as `mcp_delivery`: `project_servers`, `project_servers_source`, `project_source_outcome` (`disabled`, `absent`, `no_servers`, `servers`, or `no_pinned_source`), `repository` and full `commit` when a pinned read ran, and every delivered server in `servers` (`name`, `origin` as `project` or `hashd`, `transport` as `stdio` or the definition's declared type, plus `command` and sorted `env_keys` for `stdio` servers — env variable names only, never env values, header values, args, or harness-substituted values). Launches refused for MCP reasons record no attempt. What the agent reported loading or connecting at start-up (claude's `system`/`init` frame: plugins, skills, MCP servers, slash commands, subagents, plus the settings files in its config directory) remains stored separately on each attempt's transcript meta as `agent_profile`; a field the agent version does not report reads `not reported by this agent version`. Each such run also replaces the agent's latest report for the project, `<project>/runs/agent_profiles/<agent>.json` (with the run's stage, run id and time), and doctor lists that per-stage agent, or "not reported yet". Doctor starts no agent: a read endpoint must not spend tokens or run a project's hooks. hashd installs or updates an agent binary only on request: `hashd runner tool update <runner> <agent>`, `hashd runner tool update --all` and `hashd runner tool install <runner> <agent>`, offered to the runner's owner or an administrator (`AuthorizeRunnerManage`) on a connected runner, run as the runner's user without sudo, using the proven installer's declared `update` or hashd's own install into its tools directory (`hashd_install`) (**Dispatched operations and their visibility**, `DispatchAgentTool`). It never pins a version; otherwise it detects, reports (`hashd agents`, doctor, `hashd runner show`), and refuses with the install hint. OpenCode subscription sign-ins are deliberately unsupported for server-side credentials (Anthropic prohibits subscription OAuth in third-party harnesses); OpenCode registers by provider API key only.

OpenCode registers by API key only: its credential's `model` carries the provider in OpenCode's `provider/model` notation, a stage may select another model from that same provider, and a different provider is refused rather than run on the host's credentials. Subscription logins stay excluded.

agy runs on Google Cloud's agent platform (Vertex AI) from a personal Application Default Credentials registration: `hashd agents login agy --method adc --options project=<id> --options location=<region>`, with the ADC JSON from `--file <path>` or piped stdin (`... < <path>`). The CLI never reads `~/.config/gcloud` on its own; on a terminal without `--file` it refuses and names both routes. The method comes from agy's declared `credential` block on its `agent-platform` auth method (`server/internal/config/defaults.yaml`), which `agentcred.Supported` adds after the API key, so an API key stays agy's default. The JSON is one of the four ADC types Google's auth libraries read, checked at registration against the block's `document` shape: `service_account` (a service-account key), `authorized_user` (what `gcloud auth application-default login` writes), `impersonated_service_account` (`gcloud auth application-default login --impersonate-service-account`), and `external_account` (workload or workforce identity federation). Non-JSON, a missing or unknown `type` and a missing required field are refused naming only the declared types and fields, never the pasted content. `adc` is personal-only: a `--scope project|server` registration is refused (`agent_credentials.shared.personal_only`, the same command without `--scope` as its help) before the generic shared-API-key refusal, in the API and the CLI. `project` and `location` are required on `adc` and refused on `--method api-key`, personal or shared. Every refusal precedes sealing, so an existing personal or shared agy registration stays in place. Each run materializes the JSON at 0600 in the owner's agent home and points `GOOGLE_APPLICATION_CREDENTIALS` at it, with the project and location on `GOOGLE_CLOUD_PROJECT` and `GOOGLE_CLOUD_LOCATION`; no agy settings file is written. Agent Platform API keys (`GOOGLE_API_KEY`, Express Mode) and agy's `oauth-business` sign-in are not supported.

### Stage-agent resolution

`agents.EffectiveStageAgents` is the one stage-agent resolver. The runner's
command build, credential injection, the run preflight, doctor's
dependency probe and `GET /projects/{name}/stage-agents` all take their agent
from its ladder, `stageAgentLayers.resolve`, which reads the system and project
layers on every call, so a stage or role write applies at the next stage launch
without a restart. `match` walks six rungs for the stage (its base stage for a
resume stage, so a resume follows its base stage's role too) and its role
(`agents.StageRole`), first match wins:

1. project `stage_agents.<stage>`
2. project `stage_agents.<role>`
3. system `stage_agents.<stage>`
4. system `stage_agents.<role>`
5. project `stage_agents.reviewer`, for `adjudicate` and `scope_adjudicate` only
6. system `stage_agents.reviewer`, for `adjudicate` and `scope_adjudicate` only

and the stage's `default_agent` after them. Rung order makes the reviewers'
agent the adjudicators' fallback: an adjudicator stage entry or a
`reviewer_adjudicator` entry in either layer outranks both reviewer rungs. The
matched entry is then checked: an agent not in the registry (`Undeclared`), or
with no template for the stage's shape (`MissingShape`), keeps the stage on that
entry rather than falling back to the stage's default agent or a lower rung, and
launch refuses it with a prelaunch Diagnostic (`stage.agent_undeclared` /
`stage.shape`) so no other agent runs in its place. `StageAgentResolution`
reports the matched key (a role's key when a role rung matched), its layer, the
role whose entry chose the agent, and whether the reviewer fallback did.

The same resolution carries the stage's model and effort
(`StageAgentResolution.Model` / `.Effort`), resolved by
`stageAgentLayers.resolveValues`. `walk` climbs the `stage_models` and
`stage_effort` sections on the six rungs above, for the base stage's key on a
resume stage, bounded to the rungs at or above the position of the
`stage_agents` rung that chose the agent; a stage on its default agent walks
every rung. Hence a stage pinned by its own entry ignores its role's entry, an
agent chosen by a project role entry ignores system entries, and an adjudicator
takes the `reviewer` rungs only on the reviewer fallback or its default agent.
With no entry, a stage launching its default agent -- by default or because a
`stage_agents` entry chose that same agent -- takes `stages.<stage>.model`
(project, then system, the merged map's answer; a resume stage reads its own
key), else the stage's declared model and effort; what it declares nothing for,
and every value on another agent, is the launching agent's registry `model` and
`effort`. `stages.<stage>.model` and `stage_models` coexist: the former names a
model for the stage's default agent and so never follows the stage to another,
and a `stage_models` entry outranks it. A `stage_models` entry records the
agent it was set for and applies only to that agent; a plain-string entry
applies only where the stage launches its default agent. Each value reports its
source (entry, `stages.<stage>.model` or default), key, layer, role and
reviewer-fallback flag, and `Applicable`: whether the launched command has a
slot, meaning it carries `{model}` / `{effort}` and the agent declares
`model_template` / `effort_template`.

`buildStageCommandWithShape` renders those values. `applyStageAgentOverride`
swaps only the command and agent, an explicit invocation shape recomputes the
slots for the command it substitutes, and a value with no slot renders nothing
(`renderAgentPlaceholder` sends no bare value for an agent with no template).
`stageCmd.model` / `.effort` hold what was rendered, "" when not applicable, so
`attributedModel` (the reported model still wins), cost capture's `configured`
fallback, `CredentialInjector` and the codex app-server chat arguments all see
the model the stage launched with.

The settings schema (`server/internal/api/settings_schema.go`) takes
`stage_models.<stage|role>` and `stage_effort.<stage|role>` at both scopes:
`hashd config set|get|reset stage_models.<key>` for the system layer,
`hashd project config set|get|reset stage_models.<key>` for the project layer,
and the same for `stage_effort`. `resolveStageValueKey` accepts a configurable
stage or a role and refuses an unknown name with `unknownStageAgentNameError`;
a write to a resume stage is refused by `rejectResumeStageAgent`, which names
the base stage's key, and a read of one reads that key. Values are stored as
opaque strings, an empty one is refused, and a reset clears exactly the named
entry. System writes pass `requireCentralConfigAdministrator` as every system
config write does. Doctor reports an entry under either section naming neither
a configurable stage nor a role, resume names included.

`setStageValueWrite` (`server/internal/api/stage_value_write.go`) stores a
`stage_models` or `stage_effort` write inside the scope's read-modify-write
(`config.UpdateProjectConfigRaw` / `config.UpdateSystemConfigRawAt`), and
`validateStageValueWrite` runs there on the layers as the write leaves them; a
refusal aborts the write. A project write resolves against system + project, a
system write against the system layer alone (project nil). The covered stages
are the stage and its resume, or the role's stages and their resumes, plus
`adjudicate` and `scope_adjudicate` for `reviewer`. Each is resolved by
`agents.StageAgentsOnLayers`, the layer-taking entry over
`stageAgentLayers.resolve`, so the validator and the runner give one answer.
Where the resolved value is the written entry (same key, same layer), the write
is refused with a 400 when the value is not `Applicable`
(`<scope>.config.no_value_slot`, naming the stages, their agent and the
`stage_agents` entry that chose it), or when an effort is not in the effective
agent's `effort_levels` (`<scope>.config.unaccepted_effort`, listing them:
claude `low`..`max`, codex `low`/`medium`/`high`, no other agent has an
`effort_template`). A covered stage where the entry does not apply is not
checked; `MutationOutput.Body.Warnings` names it with the `stage_agents` key
and layer that chose its agent, and any higher-ranked entry that supplies the
value (`<scope>.config.stage_value_not_applied`). Model names are never checked
against a provider.

`roleStageMap` (`server/internal/agents/registry.go`) puts every configurable
stage in exactly one of four roles; a resume stage takes its base stage's role:

- `planner`: `breakdown`, `browser_classify`, `chat`, `concern_triage`,
  `detect`, `failing_tests`, `plan_add`, `plan_split`, `pm_annotate`, `pm_describe`,
  `pm_discovery`, `pm_docs`, `pm_edit`, `pm_refine`, `pm_route`, `pm_spec`,
  `tech_tree`
- `coder`: `fix_generation`, `implement`
- `reviewer`: `final_review`, `review`
- `reviewer_adjudicator`: `adjudicate`, `scope_adjudicate`

A role write, from `applyProjectConfigSet` (project) or `applySystemConfigSet`
(system), stores the single `stage_agents.<role>` entry in its layer and
touches no per-stage entry. `stages-use` at either scope (`setStagesUseRoles`)
sets all four role entries in its layer and removes every per-stage entry in
that layer, so each stage resolves through its role; the other layer is
untouched. The settings schema resolves the bare role name and
`stage_agents.<role>` to that entry for set and reset; reads (`get`/`show`)
take only `stage_agents.<role>`. A role reset removes the entry together with
that layer's `stage_agents.<stage>` entries for the role's own stages and no
other role's.

Every stage or role write, at either scope (`hashd config set`,
`hashd project config set`), passes one validator, `validateStageAgentWrite`
(`server/internal/api/system_config.go`), inside the scope's config update and
before anything is stored. It refuses, each as a Diagnostic sourced
`system.config.*` or `project.config.*`:

1. an unknown stage or role (400), with a "Did you mean" for the nearest
   configurable stage and the nearest role, and the valid stages and roles;
2. an agent not in the registry (400), with a "Did you mean" over the registry
   names and the valid agents;
3. an agent whose status is not `active` (409), unless the write carries
   `force` (`--force` at both scopes);
4. an agent missing the shape of any stage the key covers, resume stages
   included (`stageShapeGaps`), with the resume-stage guidance when the gap is
   one.

A stage key covers its stage and a role key its role's stages. A
`stage_agents.reviewer` write also covers each adjudicator stage that, on the
layers as the write leaves them, would resolve through that reviewer entry by
the fallback; `agents.ReviewerFallbackStages` answers that from `match`, so the
validator and the runner share one ladder. An `adjudicate`,
`scope_adjudicate` or `reviewer_adjudicator` entry that outranks the reviewer
takes its stage out of the check. `stages-use` keeps its own path: it writes
the four roles and reports shape gaps as warnings instead of refusing; a
stage the agent has no shape for stays on that agent and its launch is
refused (`stage.shape`), never moved to another agent. An existing
`stage_agents` entry naming an agent absent from the registry is refused at
launch in the same way (`stage.agent_undeclared`).

### MCP tool declarations

A tool hashd gives its agents as an MCP server is declared once, as a
`config.MCPTool` (`server/internal/config/mcp_tools.go`): its server name, the
project setting that turns it on or off, the agent hooks that belong to it,
the prompt templates that describe it, and a prompt variable. The declaration
has three readers, and none of them decides on its own what goes with a tool:

- **The launcher** (`agents`) builds the tool's server definition with its
  declared hooks on it (`MCPServerDefinition.Hooks`). An agent's launch
  installs the hooks of the servers it carries, so a server that is left out
  takes its hooks with it.
- **The prompt renderer** is handed the project's `mcp` settings by its
  caller (`prompts.RenderFor`): the server's prompt read for a runner stage,
  discovery, add-commit and detection each know their project and pass them.
  It renders an off tool's sections as nothing and gives every template the
  tool's variable; it reads no configuration itself, and `prompts.Render`,
  which is given no settings, refuses a tool's section. Stage prompt
  builders do not check the setting.
- **The server** answers for the setting where a runner cannot read it.

The code graph (`config.CodeGraphTool`, setting `mcp.code_graph`, project
scope, on by default) is the one tool declared. With it off:

- `agents.checkoutCodeMap` does not refresh the launch checkout's code map
  and names none, so the launch has no `code` server and no grep redirect
  hook.
- `runflow.IndexCodeMap`, the one path that indexes a workstream's checkout
  (provisioning, activation, reset, checkpoint reset, a rebuilt checkout),
  still records the story-named code-map name first and then indexes
  nothing. A runner learns that from the name record's answer
  (`RunnerStageWorkstream.code_graph_off`); the server's own index step
  (`Server.IndexWorkstreamCBM`) reads the setting itself. Startup does not
  rebuild a missing index for the project.
- The code query routes refuse through `Server.requireCodeGraph` (409,
  `code.code_graph.off`), in `resolveCodeTarget` and the code-map tool route.

Each reader takes the setting as it stands when a stage starts; nothing is
migrated when it changes. See docs/AGENT_MANAGEMENT.md, **hashd's MCP tools
and the code graph**. Injection of repository-declared MCP servers from the
pinned `.mcp.json` is controlled separately by `mcp.project_servers`; see
docs/AGENT_MANAGEMENT.md, **`mcp.project_servers`**.

AI stages read the project's configured trackers through the read-only
connector tools on `hashd-tools`, which the launcher gives every stage that
names a project, chat included (`mcpServerDefinitions`). Those tools run on
the server with the work owner's account; the agent's environment holds no
connector or credential. A read-only run (an invocation shape with
`writes: false`), chat included, sees and calls only the tools declared
read-only. The declaration: docs/CONNECTORS.md, section 3,
**Connector-Provided Tools**.

### Agent error classification

The agent launcher (`agents.RunStageWithOptions`) classifies final agent output as `success`,
`interrupted`, `api_rejection`, `context_exhausted`, `session_not_found`, the
agent-auth family (`agent_needs_login` / `agent_needs_api_key` /
`agent_invalid_api_key` -- non-retryable but resumable after re-auth),
`usage_limit` (a 429 whose body names the account's session/usage limit --
at most one immediate retry), `transient`, or
`upstream_overloaded` (the 429/503/529 capacity family, carrying the parsed
status). `prelaunch_refused` (`agents.ClassifyPrelaunchRefusal`) classifies
the invocation error rather than output: the runner refused the launch on
configuration (a `stage_effort` value the agent does not accept), so no agent
ran. It is never retried and carries the refusal Diagnostic -- key, layer,
accepted levels, remediation -- which consumers surface unchanged.
`delivered_read_refused` (`agent.delivered_read_refused`) is an attempt whose
harness's own permission layer refused to read an input the launch delivered:
the harness's adapter (`harness.ReadRefusalReader`) reads the refused paths and
their whole stated reasons from its own error records, never the agent's
narration or a tool's output, plus every permission notice of the run that no
record ties to one call (OpenCode runs tool calls concurrently, so its stderr
lines cannot be paired with them), which the message carries apart, except an
OpenCode `external_directory` rejection, each of whose patterns names a
refused directory itself and so is a refusal of it on its own (a shell read leaves
only that line); core resolves each (a relative one against
the directory the attempt launched in) and matches it against the directories
the launch delivered for reading. It fails the attempt even when the process
exited 0 or gave no answer, and is never retried: neither the empty-response
allowance nor a retry header schedules another attempt. The evidence rides
structured on `StageResult.ReadRefusal`, and `agents.ReadRefusalDiagnostic`
is its one Diagnostic: title, every refused location with the harness's whole
reason in `detail` and under `data.refused`, the unpaired notices under
`data.notices`, code `agent.delivered_read_refused`, and the recovery (allow
the harness's own permission configuration to read the paths, which the fence
already permits; the run transcript holding the records). The shared failure
carriers return it whole and unbounded -- `agents.NewCallFailure` (judges),
`agents.SignInFailure` (implement and the other stages that already surface a
sign-in Diagnostic), and review's terminal map. A refused attempt usually
returns a nil invocation error, and one a stage timeout followed returns a
`RunStageError` beside the evidence, so consumers ask the result through
`agents.ReadRefusalError` before the invocation error, before reading output and
before any fallback: chat (no fresh send after a refused resume, no reply
persisted, the refusal Diagnostic stored on the turn's user row and served
as its message's `failure`), both repo routers (no fallback route), the planner (never a retried
planner timeout) and discovery (before its resume fallback), the failing-tests
reader (whose refusal stops the build, test and baseline stages instead of
logging, and is returned whole rather than as a classification failure's
cause), the docs update, adjudication's re-author leg (the judge's failed stop,
through `runflow.newJudgeFailure`), and the conflict resolver, whose attempt
loop stops on it as on a prelaunch refusal. A runner whole-stage result
carrying the code is non-retryable (`runnerconnect.wholeStageError`), so no
stage workflow launches it again. It outranks implement's
made-no-changes, unusable-output and declared-stop handling and its fresh
fallback: an implement resume it ends gets no fresh session and is not read for
clarifications, and the stage's `run_failed` record stores the Diagnostic.

The classifier reads only the agent's own text. Each agent declares, beside
its `stdout_format`, the paths inside its JSON stdout events that carry tool
traffic -- its tool calls and their output (`tool_output_fields`: codex's
`item.command`, `item.aggregated_output`, `item.arguments` and `item.result`;
claude's `tool_use` and `tool_result` content blocks and `tool_use_result`;
opencode's `part.state`, the whole state of a tool call);
`agents.agentOwnText` drops them before the final classification and the
retry decision read the stream, so a file the agent read, a command it ran or
a test it wrote that quotes an error never decides the failure. An agent that declares none is
read whole. An agent may also declare `error_event`, where its stream states a failed
provider request (opencode: an `error` event, its status at
`error.data.statusCode` and its message at `error.data.message`); that status
is routed as claude's and codex's structured errors are, so a 401 there is an
auth failure, and a status that routing does not decide classifies as before.

The same stream counts the agent's tool calls for `code_tool_calls`. An agent
that declares `tool_calls` (codex: the `item.completed` event, its `item`, the
item's `command`, `server` and `tool`) is read as declared: a finished shell
command counts once per search or read program it runs, a shell's `-c` script
read for its own commands, and a finished MCP call counts as kind `mcp` --
but not a call to the `code` server when the agent declares
`mcp_env_forwarding`, because the shim, given the run's token by name,
records that call itself. An agent that declares no `tool_calls` (claude) has
every tool name or command any JSON event carries read, as before.

Structured error events decide before any prose pattern. A claude error
envelope (`is_error`, or `terminal_reason: "api_error"` plus
`api_error_status`) routes by status. A `codex_jsonl` stream's error events
(`error`, `turn.failed`, `item.failed`) decide next (`classifyCodexEvents`):
the event's own message, with stderr, names an auth failure or an exhausted
context, and otherwise its status routes it -- the agent's narration in its
other events never decides. Prose patterns apply only to a stream that states
no error event. Only the transient/upstream family is retried. The response envelope
carries `classification` and `classification_message`; Python callers consume
those fields and do not classify or retry themselves. An auth-family
`classification_message` is the agent's own auth sentence, never the raw
output or its JSON envelope.

Provider context-rejection forms belong in the shared classifier for every
agent, not a single agent branch.

#### Failure catalogue

`server/internal/failure` is the closed table of failure kinds. Each row is a
stable code string, a class (`transient` -- hashd retries it; `waiting` -- it
clears after an interval hashd does not retry within; `terminal` -- it needs a
human), a cause (one sentence naming what the received error establishes) and
a policy naming the existing retry path: `PolicyNone` (no automatic retry),
`PolicyAgentAttemptLadder` (the agent-run attempt ladder gated by
`agents.IsRetryableClassificationKind`), `PolicyMergeflowBackoff`
(`mergeflow.retryWithBackoff`) or `PolicyRunnerRequestRetry` (the runner's
request retry loop, `runnerconnect` `Client.retryRequest`). A policy names the path only; its counts and
waits stay in the function it names. A row is `transient` exactly when its
policy is not `PolicyNone`, and each row's class states what hashd does with
that failure today.

`failure.Code` has an unexported field, so the table's rows are the only
non-zero codes; the zero Code means no code. `failure.Parse` and
`UnmarshalText` refuse a string with no row. Class, cause and policy are
looked up from the code and never stored or passed in. Adding a kind means
adding one row.

A kind is classified only from the received error -- its output, its HTTP
status, the bound that fired. No cause speculates about the host, the network
or remote load.

`AgentErrorClassification.FailureCode` maps the classifier's outputs onto the
`agent.*` rows: success maps to no code, and an `Unrecognized` result is read
ahead of its `transient` kind. It is one of two failures, told apart by
`EmptyReply`, which the attempt ladder sets when the agent exited cleanly with
no response text: `agent.empty_reply` (the ladder retries it) or
`agent.unreadable_output` (output, or none, that matched no pattern; the ladder
stops after that attempt, so it is `terminal`). For a kind the ladder's kind
gate admits, an `x-should-retry` header in the output -- the upstream's own
statement about the failure, carried as `ShouldRetry` where the ladder reads
it -- is read before the kind: `agent.retry_requested` (`true`; the ladder
retries it) or `agent.retry_declined` (`false`; it stops, `terminal`). An empty
reply retries whatever the header says. The agent transient rows
(`agent.transient`, `agent.upstream_overloaded`, `agent.empty_reply`,
`agent.retry_requested`) name the agent ladder, not mergeflow's backoff.
The agent ladder permits at most one immediate retry for an account usage limit. A failed run releases its slot on exit and can be retried manually.

Known gap: for an agent other than claude or codex, overload text such as
`service_unavailable` classifies `upstream_overloaded`, but the ladder's
retry check reads only `genericRetryablePatterns` for those agents, which do
not name it, so the attempt stops while its code reads `transient`. Classification and retry do not read the catalogue.

The review judge (adjudicate with `KindReview`, `server/internal/stages/adjudicate`,
driven by `runflow/adjudicatedriver.go`) classifies the verdicts that name the
wrong level of the authority hierarchy: `adjudicate.plan_defect`,
`adjudicate.ac_conflict`, `adjudicate.ruling_defect` and
`adjudicate.ruling_conflict`. Each is `terminal` with `PolicyNone`: it needs a
human's change to the level it names, and hashd never retries it.

On the upgrade from a release with reset timers, during the old server’s drain, list open timers directly with `temporal workflow list --namespace hashd --query "WorkflowType = 'UsageLimitRetryWorkflow' AND ExecutionStatus = 'Running'"` against the deployment’s Temporal service. Terminate each listed execution by its exact workflow and run IDs. Repeat the listing and confirm it returns zero executions before replacing the worker. The new worker has no timer handler. Housekeeping retires outstanding reset-time intents without dispatching them.

The run row records recovery triggered by sign-in or server availability. A run whose `run_failed` has
failure code `forge.needs_sign_in` records the intent in the outcome
encoder's own transaction (`recordRunOutcome`, under whichever authority the
outcome carries: its occurrence, a whole test stage's included, or, for an
unbound outer-leg sign-in failure on placed work, the run's `run_started`
execution chain, `checkRunExecution`, which also owns that leg's release
(`DeregisterRunnerInput.Execution`) and records a `pr_fold_publish` sign-in
failure though it gets no intent), state `scheduled`, with `trigger: sign_in`,
`owner_id`, `credential_key` and `account` taken from the failure's `owner_id`,
`host` and `username`, and no `retry_at`. The standing failure says hashd
retries once when the owner can use that key again. Operator supersession is
unchanged. A failure publishing to the open PR writes no intent: at
`pr_fold_publish`, or a commit stage's push of a fix to the PR, whose payload
the cycle marks `pr_publication` and whose help gains `hashd pr push <ws>`; a
checkpoint push keeps its intent (the operator
ruling of 2026-10-24: hashd never retries a PR push, a merge or a PR create by
itself, and merge, PR create and PR push never reach `NotifyRunOutcome`).
Their failure records name the re-run instead, after the refusal's help: merge
through `withRefusal` (`hashd merge <ws>`, on `MergeFinishAdmission`'s and the
archive's stops), PR create and PR push through `unfinishedAttempt`
(`hashd pr create <ws>`, or `mergeflow.PRPushCommand`'s `hashd pr push <ws>`,
`--sync` for a sync push), unless the help names it already. The run's fold
publish passes no re-run there: its `PublishAdvice` names the push. A
failure at `provision` does write one. Its run has not written its `runs` row,
so the intent writer (`recordRetryIntent`) writes that run's failed row,
`failed_stage` `provision`, in the same transaction, through the shared result
encoder and dated from the start the run's begin reported
(`RunnerBeginRunResult.StartedAt`, carried as `RunStartedAt` on the
provisioning input and the run-outcome input), the start `run_started`
records. That start does not depend on the `run_started` write landing:
`RegisterRunner` logs a failed claim write and the run proceeds. Only an
outcome that carries no start reads the recorded one (`GetRunStartedAt`); a
run with neither is refused rather than dated from its failure. An unplaced run's
provisioning failure reaches it through `NotifyRunOutcome`, after the run's
release; its run row is written earlier, with the `provision_error`, so an
operator action in between supersedes the intent that notification writes. A
placed run's provisioning failure writer (`provisionFailWithSource`, through
`FailPreparedProvisionWorkstream` / `FailBoundProvisionWorkstream` /
`ResumeBoundProvisionWorkstream`) records its `run_failed` itself and writes
the intent inside its own authority-checked transaction (`recordRunOutcome`),
so the failure and the intent roll back together. A classified refusal keeps
its payload on every provisioning path: a server-side clone or fetch, a
runner's acquisition (`remoteFailure` returns the source's Diagnostic, carried
as the receipt outcome's `Failure`), and a baseline command refused for its
credential (`baselineResult.LaunchFailure`); a stage workspace rebuild
(`PrepareHeldStage`) returns it as itself, not its generic rebuild failure. The `provision_error` row serves
the intent's fact with the classified record.

A `sign_in` intent is fired by its owner's credential becoming usable. The
trigger sources are the server's credential writes: the core's post-commit
change hook (`ssocred.Core.SetOnChange`, wired to `queueSignInRetries`, which
queues the owner for its sign-in retries) covers a
successful Entra sign-in, an account-reuse binding and a bind; the `PUT
/forge-tokens/{host}` handler queues the owner after the store commits, since
the core notifies only when the key was bound. `ScheduleUsageLimitRetry`
queues the owner too, so a sign-in that landed before the failure committed is
not missed. The queue is the generic `entryQueue`, so the hook never blocks; `RunSignInRetries` drains it, and `retrySignInsFor` walks every
project's `ListPendingSignInRetries` (scheduled `sign_in` intents of that owner
and key). Usable is stored state only (`usableSignInKeys`): a key whose
`ProjectedState` is `usable`, a rebinding included, or one the owner holds a
static token for in the forgetoken store; nothing contacts Entra or Azure
DevOps, and a removed owner has no usable key. A usable intent is dispatched
through `RetryUsageLimit` itself (its match accepts a `sign_in` intent with no
`retry_at`): lifecycle lock, `failedRunStillCurrent`, CAS `scheduled` to
`fired`, `dispatchWorkstreamRunWithTransitional`, then the receipt, Operation
`sign_in_retry`. Unlike the timer, it is not called while the failed run's
own workflow is open (`fireTriggeredRetry`): the failure's handoff runs inside
that workflow, and admission would refuse the dispatch and spend the attempt.
Housekeeping (`recoverUsageLimitRetries`) fires a scheduled `sign_in` intent
whose key reads usable, and reports a `fired` one unconfirmed at once, under
the lifecycle lock, never resending it: it has no timer execution to wait for.
Supersession is the timed intent's: an operator action, a newer run or a
closed workstream retires it, and a retried run that fails the same way gets
its own intent on its own run row.

A third trigger, `available`, waits out a server that could not serve a stage.
A runner stage that ended on the server's own 503 answer to one of its calls
carries failure code `server.unavailable` (`waiting`), set by the runner's
whole-stage error unless the server's Diagnostic named a code of its own other
than a transient one: a 503 carrying a transient code still fails with
`server.unavailable`. That
answer, and only it, is the mark: neither Temporal's default retryability nor
the runner's default retry flag makes a failure wait. The outcome encoder
records its intent the way it records a `sign_in` one (`runRetryIntent`,
`recordRetryIntent`), with `trigger: available`, no `retry_at` and the same
`pr_publication` exclusion. It uses no timer: each housekeeping sweep
(`recoverUsageLimitRetries`) fires a scheduled one through `fireTriggeredRetry`
and `RetryUsageLimit`, receipt Operation `available_retry`. The dispatched run
is the check: a run that meets the answer again fails with an intent of its
own, so the workstream waits sweep by sweep. `fireTriggeredRetry` leaves a
sign-in or available intent scheduled while the failed run's workflow is open,
and `RetryUsageLimit` takes a triggered intent's execution admission before its
CAS and holds it through the dispatch, so a restart hold or a pause that stands
or begins refuses before the attempt is spent and leaves the intent scheduled.
A commit-stage `server.unavailable` failure on a workstream with an open PR is
marked `pr_publication`, as a credential refusal there is, and gets no intent.
A `fired` one is reported unconfirmed as a `sign_in` one is. The standing row says hashd runs it again when the
server can serve it, checked at each housekeeping sweep. `hashd run <ws>`
supersedes it like any other intent.

Two credential removals move a scheduled `sign_in` intent to `retired`
(`retireSignInRetries`, keyed by owner with an optional key over the same
`ListPendingSignInRetries` query), each after its own commit: the `DELETE
/forge-tokens/{host}` handler after `ClearKey`, for that owner and key in every
project, and `removeUser` (beside `dropSignIns`,
once `userRemovalMu` is released, since it walks every project database), for
every key of the removed owner. Both run on a context the request's
cancellation does not end. `RetryUsageLimit` admits a `sign_in` intent on
stored state read at the moment of dispatch (`signInOwnerState`), not on the
keys its caller cached: under the lifecycle lock and `userRemovalMu` held
shared through the CAS, as `holdOwner` holds it, a removed owner's intent is
retired with its receipt and one whose key reads unusable is left scheduled.
The logout handler holds `userRemovalMu` exclusively through `ClearKey`'s
commit, as `removeUser` holds it, so a logout never commits between a
dispatch's credential check and its CAS: the attempt is spent first, or the
check sees the key gone.
The removal is read from the `users` row, so it is seen with the credential
stores disabled too, and housekeeping (`recoverUsageLimitRetries`) retires a
removed owner's intents that the removal's pass could not. The logout's walk carries a
cutoff taken inside `ClearKey`'s transaction while the owner's credential lock
is held, so any later sign-in, and any failure after it, falls after it; it
retires only intents whose failure event is strictly before the cutoff
(`signInFailureBefore`, compared in Go at the stored microseconds), never one a
failure recorded after it, after a new sign-in. A logout is best effort by operator
ruling (2026-10-24), with no durable logout record: an intent its pass could
not retire (logged) waits on a key that reads unusable, a later sign-in to the
key may fire it once, and logging out again retires it. Each CAS goes through
`finishUsageLimitRetry` with a failed `sign_in_retry` receipt naming the logout
or the removal and `hashd run <ws>`; the `run_failed` evidence stays. A retired
intent is never dispatched or recovered: `RetryUsageLimit`, the trigger
evaluation and `recoverUsageLimitRetries` accept only `scheduled` (and
housekeeping lists only `scheduled`/`fired`), and `SupersedeUsageLimitRetries`
matches only `''`/`scheduled`, so it is never revived. The logout also fires
the core's change hook; that evaluation finds the key unusable and dispatches
nothing, whichever order it runs in. `PUT /forge-tokens/{host}` and a
rebinding are triggers and never retire.

mergeflow maps its own outcomes onto `push.*` and `forge_write.*` rows through
unexported `failureCode` methods beside each type; nothing that classifies,
reports or retries a push or a forge write reads them yet. Each
`pushFailureKind` has its row: `push.killed` names a deadline kill (the push,
or a fetch it ran first, hit its bound), and `push.refused`, `push.rejected`
and `push.unidentified` are `terminal`. `push.unconfirmed` is also terminal:
the PR push succeeded but a live origin read did not confirm its pinned commit;
the successful write is not automatically resent. `push.transport` is the one
`transient` push row. A `forgeWriteRun` maps by its outcome: `succeeded` and
`verified` to no code, `refused` to `forge_write.refused`, and `unknown` to
`forge_write.unknown`, or to `forge_write.unknown_after_refusal` when the
write's error is a resending CLI's refusal (`forge.OutcomeUnknownError.Refused`,
the test `unknownReport` makes) whose earlier sends could not be checked. All
three are `terminal`. `forge_write.not_landed` is `transient`. Push transport
and forge not-landed both name `PolicyMergeflowBackoff`, the one
`retryWithBackoff` they share. `automation.no_outcome` (`terminal`) is the code of the
automation workflow's own failed record when the action's activity ended in an
error and reported nothing, and `automation.owner_changed` (`terminal`) the code
of a run refused because the workstream no longer belongs to the user it was
dispatched to act as.

Stage isolation has no failure code: `opsfence.Prepare` never refuses. When
`stage_isolation.ops_dir` is on and the fence cannot be had, the stage runs
unfenced and hashd says so (doctor, and the workstream notice with source
`stage.ops_isolation.unfenced`). See docs/AGENT_MANAGEMENT.md, **Ops-dir
isolation**.

On the wire, a Diagnostic carries `failure_code` (the code's string, omitted
for the zero Code) and `retry_after` (an absolute UTC RFC 3339 time the failure
may clear, omitted when unknown), set by `diagnostic.WithFailureCode` and
`diagnostic.WithRetryAfter`. The originator classifies: `diagnostic.New`
replaces whatever a wrapper's options set with the code and `retry_after` of
the innermost coded Diagnostic in its cause chain, whatever the option order,
and `diagnostic.FailureCodeOf` reads the same pair off any error, `%w` chains
included. A `fsm.CurrentError` carries both through its embedded Diagnostic,
and `normalizeCurrentError` keeps a code already on the row. `failure_code` is
not `kind`, the standing-record family `fsm.ConditionIDFor` keys on, nor
`failure_kind`, the agent classifier's own string on a `run_failed` record; one
record can carry all three with different values. Python clients carry
`failure_code` opaquely and hold no copy of the catalogue.

## Sign-in credentials

`server/internal/ssocred` is the provider-neutral sign-in credential core;
Microsoft Entra ID is its only provider.

### App registration

Two settings name the Entra app registration hashd signs people in through:
`sso.entra.client_id` and `sso.entra.tenant`. Both are system-only, registered
explicitly in `newSettingsSchema` with the system write scope, so
`hashd config set` writes them and `hashd project config set` refuses them as
not writable at that level. `ssocred` owns the one grammar for both values; the
settings write and the reader call the same functions.

- `sso.entra.client_id` accepts a GUID, the application (client) ID of an
  Entra app registration, or the shipped placeholder `coderica-hashd`. Empty
  and anything else are refused.
- `sso.entra.tenant` accepts a tenant ID (GUID), a domain name, or
  `organizations`, compared case-insensitively. `common`, `consumers`, empty
  and anything else are refused: hashd does not sign in personal Microsoft
  accounts.

`ssocred.LoadRegistration` resolves both through `config.GetSystemConfigKey`
(defaults merged with the system overrides), never the project-merged config:
the registration is the server's, shared by every owner and project. The
placeholder stands for the hashd Entra app (publisher Coderica), which is not
registered yet. hashd never sends it to Entra: while it is in effect, the reader
refuses with a Diagnostic that names both keys for the customer's own app. A
malformed value left by a hand edit of `~/.hashd/config.yaml` is refused the
same way, naming the offending key.

Who may write them is who may write any system configuration
(`serverAdministrator`, `server/internal/api/admin_guard.go`): in solo mode the
operator, in team mode users with the owner or admin role. The wording guidance
uses is `identity.ServerAdministrators`.

### Entra provider

The core reaches the identity provider through an unexported `provider`
interface: silent token acquisition for (cache, account, tenant, resource),
account enumeration and removal, and redemption of a completed interactive
sign-in. Its one implementation wraps MSAL Go's `public.Client`; no exported
identifier of `ssocred` names an MSAL type, and forge code never calls MSAL.

- Callers name a `Resource` (`ResourceAzureDevOps`), never a scope. Browser
  authorization, code redemption, device-code acquisition and silent acquisition
  all request exactly these resource permissions, preserving OIDC `openid`,
  `profile` and `offline_access`:

  ```text
  499b84ac-1321-427f-aa17-267ca6975798/vso.code_write
  ```

  Code write covers PR threads and inherits Code read (`vso.code`), including
  policy evaluations. Boards uses the separate `ResourceAzureBoards` resource:
  Work write (`vso.work_write`) includes Work read (`vso.work`), including
  work-item search; Code read (`vso.code`) covers the PR-relation lookup.
  The repository resource does not request Work permissions.
  There is no `user_impersonation` or
  `.default` compatibility request. MSAL selects cache entries by the complete
  scope set and refuses partial grants. An unknown resource is refused with a
  Diagnostic before MSAL is touched.
- A client is built per operation from the registration's authority, over a
  cache accessor bound to the owner's stored bytes; whatever MSAL exports is
  what the core persists. The provider refuses to build one from an unusable
  registration (placeholder or malformed), so no request leaves the server.
  Instance discovery is off: MSAL keeps its metadata on the client, so a
  client per operation would otherwise ask public Entra before every lookup,
  a cached token included.
- A sign-in's code is redeemed in the organisation's own tenant (MSAL's
  `WithTenantID`), whatever the tenant setting, so MSAL files its tokens under
  that tenant's realm, where every later request looks them up. An ID token
  naming any other tenant is refused with a Diagnostic and nothing is stored.
- Under a domain tenant setting the provider resolves the domain to its tenant
  ID through Entra's tenant discovery: the domain's OpenID configuration
  (`/{domain}/v2.0/.well-known/openid-configuration`, through the provider's
  own HTTP client), whose issuer names the tenant ID. A failed lookup is
  refused with a Diagnostic naming the domain; it never admits a tenant.
- `classifyEntra` is the one classification. A decoded OAuth error response,
  other than with HTTP 429 or 5xx, a cache with nothing usable for the
  account, stored cache bytes MSAL cannot decode, and partial grants (MSAL's
  declined-scopes error) are a `*Refusal` carrying
  a `Reason` and Entra's `error`, `suberror` and description. Network errors,
  429 and 5xx, and HTTP failures without a readable OAuth error are
  infrastructure errors the activity retry policy retries. Neither keeps
  MSAL's HTTP call, whose request carries the refresh token or authorization
  code, nor any response body or decoder message. `Reason` is the refusal
  vocabulary, including sign-in and registration repair: `grant_invalid`
  (`invalid_grant`), `interaction_required` (`interaction_required`,
  `login_required` and the `invalid_grant` interaction suberrors),
  `consent_required` (`consent_required` and AADSTS65001, 65004, 90094, 90095),
  `scope_invalid` (`invalid_scope` and AADSTS70011, 650057),
  `consent_or_configuration_required` (AADSTS650056 and partial grants),
  `no_cache_entry`, `refused`, `state_unreadable`, and `client_id_changed` and
  `tenant_not_allowed`, which only the core's own checks name. Every refusal
  Diagnostic also carries one sentence, built by `refusalOptions` from the
  AADSTS code (read from the description prefix when the stored refusal keeps
  no `error_codes` array), the standard OAuth error name, or the reason: it
  says what is missing and who can fix it (the person signing in, an Entra
  administrator of their tenant, or the hashd server administrator for
  `sso.entra.client_id` / `sso.entra.tenant`), naming the app by the client id
  in effect and Entra's code. The credential reads serve the same sentence,
  derived on read in the core's `State` from the account's recorded refusal,
  as `refusal_explanation` on a `needs_sign_in` key; `hashd forge status`,
  the project credential list and the Web forge credential list show it as the
  key's reason instead of composing their own line.
- An account homed in the consumers tenant
  (`9188040d-6c67-4c5b-b112-36a304b66dad`) is reported as personal.

For a customer app, a server administrator registers a public client with
`http://localhost` under Mobile and desktop applications and enables public
client flows for device codes. In the Entra admin center, select the app's
API permissions > Azure DevOps > Delegated permissions, replace any old broad
permission with the forge Code write form above, and have a tenant administrator select
Grant admin consent when tenant policy requires it. Configure the server:

```sh
hashd config set sso.entra.client_id <application-id>
hashd config set sso.entra.tenant <tenant-id, domain or organizations>
hashd forge login --host dev.azure.com --scope <organisation>
hashd forge login --host dev.azure.com --scope <organisation> --device-code
```

The last two commands are browser and headless alternatives. Existing users
run one after the administrator updates permissions/consent. A historical broad
access token cannot satisfy the new set; MSAL must acquire for that set before
reuse can bind an account. Missing consent records the existing refusal and
enters the interactive path. Successful consent clears the refusal and restores
held-account reuse, cached acquisition and silent renewal without an
unconditional consent prompt. Cache persistence, owner locks and compare-and-swap
remain unchanged; no rollout marker or migration is used.

Boards can select the owner's renewable Entra binding for its organisation,
alongside PAT and pasted access-token methods. `openPersonalAccount` acquires
`ResourceAzureBoards` through `ssocred.Core.Token`; it never uses the forge's
repository-token callback. `personalAccountHost` retains only the selection and
acquires the current token on every invocation under the core's owner lock.
This covers reads, tools, outbound notes and connector events, independently
of housekeeping refresh. A removed or refused selected binding stops delivery
before any fallback-account path. Delivery outcomes and their durable failure
records preserve provider Diagnostics, including explanations and recovery steps.
Credentials are handed only to the connector subprocess environment, stay out
of Temporal inputs/results, and are redacted from connector output. Pasted
tokens still require replacement by their supplier. See
[the scope audit](AZURE_DEVOPS_SCOPES.md) for endpoint evidence.

`server/internal/ssocred/entrafake` is a fake Entra for tests: a TLS server
answering the tenant OpenID metadata and `/oauth2/v2.0/token`, with scripted
answers (rotated refresh token, OAuth errors, 429, 5xx, dropped connection) and
a request log. `Domain(domain, tenant)` maps a domain to the tenant its
metadata names; an unmapped domain answers `invalid_tenant`.
`IssueCodeFor(identity, challenge)` issues a code that redeems only with a
`code_verifier` whose S256 is the challenge, answering `invalid_grant`
otherwise. `/oauth2/v2.0/devicecode` issues device codes; the device-code
grant (the RFC 8628 URN, or the short `device_code` MSAL sends) answers
`authorization_pending` until `ApproveDevice(userCode, identity)` signs the
code in, and `expired_token` once its lifetime (`DeviceCodeLifetime`) has
passed or `ExpireDevice(userCode)` ends it. Every request logs the tenant it
named. Point the
provider at its `Host()` and `Client()`; outside the package,
`ssocred.WithEntra(host, client)` passed to `NewCore` does so.

### Credential core

`ssocred.Core` is built once per process in `server/internal/api/server.go`,
beside `forgetoken.NewStore`, from the system DB, the shared
`secretbox.Cipher` and `ssocred.LoadRegistration`. An owner is a user id, or
nil for the unowned owner, as in `forge_tokens`; a credential key is an opaque
string. Its operations:

- `Accept(owner, key, SignIn)` redeems a completed interactive sign-in into
  the owner's cache, stores the account and creates or replaces the key's
  binding, in one transaction. `SignIn` is provider-neutral with unexported
  contents (`AuthCodeSignIn`: code, redirect URI, PKCE verifier, resource,
  and the organisation's tenant ID the sign-in went through, which the key is
  bound under; anything but a tenant ID is refused before Entra is asked).
  The redemption runs under the owner's lock, so it cannot race a renewal of
  the same cache.
- `Bind(owner, key, username, tenant)` binds a key to an account the owner
  has already signed in with, in a tenant named by its ID (empty for the
  tenant the account signed in to); an alias or malformed tenant is refused.
- `ClearKey(owner, key, write)` removes the key's binding, and runs the
  caller's write on the same transaction under the owner's lock, reporting
  whether the key was bound and the account's username. The forge-token
  routes pass their own write to it (see **One credential per key** below).
- `State(owner)` reports each key redacted: key, provider, tenant ID, account
  username, account state, reason, last sign-in and last renewal.
- `Token(owner, key, resource)` returns an access token for the key's
  binding; see **Tokens** below.
- `BeginSignIn(owner, key, flow, newAccount)` begins a sign-in attempt for
  the key and returns its random attempt ID (never the OAuth state). A key
  holds at most one attempt: beginning one replaces the current one, ending
  the replaced attempt's context so work waiting on its person stops.
  `SetSignInPhase`, `CompleteSignIn` and `FailSignIn` are conditional on the
  attempt ID and on the attempt being in flight, so a replaced attempt's late
  write changes nothing and an outcome is final. `SignInStatus(owner, key)`
  returns the key's current or latest attempt's record. `ReconcileSignIns`
  runs once at server start and records every attempt left in flight as
  failed, telling its person to run the login again. Should that pass fail,
  `SignInStatus` records the same failure for any record in flight whose
  attempt the process does not hold before returning it.
- A browser sign-in's PKCE half is server-held. `BeginBrowser(owner, key,
  attemptID, tenant, redirectURI)` refuses an unusable registration, a
  redirect that is not loopback (`ValidateLoopbackRedirect`: http, host
  `localhost`, 127.0.0.0/8 or `::1`, explicit port, no user info, query or
  fragment) and a tenant that is not a tenant ID. It generates the verifier
  and state with `crypto/rand` and holds them in memory on the attempt. It
  then builds the address with MSAL's `AuthCodeURL` in the organisation's
  tenant and adds `state`, the S256 `code_challenge` and, for a new-account
  attempt, `prompt=select_account`, because MSAL v1.10.1's options carry
  none of them. The attempt moves to `awaiting_browser`.
  `StageCompletion(owner, key, state, code)` compares the state in constant
  time and spends it. It holds the code on the attempt, moves it to
  `redeeming` and returns its ID. A mismatch, a repeat or no browser attempt
  in flight (replaced, finished, or begun before a restart) is refused with
  nothing written, by one Diagnostic naming `forge.LoginCommand(key)`.
  `RedeemStaged(owner, key, attemptID)` redeems the code with the held
  verifier and returns once Entra has answered. Its cache accessor takes the
  owner's lock only then, as the device-code wait's does, so the redemption
  request never waits behind another of the owner's operations; the lock
  wait and the store run on under the attempt's context, and
  `AwaitRedemption` returns their outcome. The store is `Accept`'s, with
  the attempt recorded `bound` in the same transaction, which re-checks
  that the attempt is current and stores nothing if it was replaced. The
  verifier, state and code never leave server memory.
- A device-code sign-in's device code is server-held too.
  `RequestDeviceCode(owner, key, attemptID, tenant)` refuses what
  `BeginBrowser` refuses and a domain setting whose tenant cannot be looked
  up, then asks MSAL's `AcquireTokenByDeviceCode` for a code in the
  organisation's tenant. It holds MSAL's `DeviceCode` on the attempt, moves
  it to `awaiting_device_code` and returns the `DeviceCodePrompt`: user code,
  verification address and the expiry Entra returned.
  `AwaitDeviceCode(owner, key, attemptID)` waits under the attempt's context
  and the caller's until that expiry; hashd sets no deadline of its own.
  The wait holds no lock. MSAL reads the cache accessor only once Entra has
  issued the tokens (`AuthResultFromToken`), so the accessor takes the
  owner's lock and opens the stored cache then, as `Accept` opens it, and
  keeps the lock until the core's write commits. That write is `Accept`'s:
  compare-and-swap on the cache, binding under the organisation's tenant
  through `upsertBinding`, and the attempt recorded `bound` in the same
  transaction. A replaced, revoked or cancelled attempt writes nothing. A
  completed sign-in whose cache read or write fails returns that failure
  for `FailSignIn`. An expiry (MSAL's deadline at
  `ExpiresOn`; a transport timeout before it is infrastructure) or Entra's
  refusal (`expired_token`, `authorization_declined`) returns a Diagnostic
  naming the reason for `FailSignIn`. MSAL's polling
  reads an error response's body before returning it, so `classifyEntra`
  decodes the OAuth error from the error's message when the body is spent.
- The organisation's tenant is learned before anything reaches Entra.
  `forge.LookupAzureOrgTenant` sends an unauthenticated HEAD to
  `https://dev.azure.com/{organisation}`, following no redirect, and reads
  the `X-VSS-ResourceTenant` header, as Git Credential Manager does. One
  tenant ID is the organisation's tenant. An absent header or only the
  all-zero tenant, on any status but 408, 429 and 5xx, is
  `*forge.NoEntraTenant`, whose refusal names the piped static-token
  `forge.LoginCommand(key)`. The network, 408, 429 and 5xx wrap `forge.ErrAzureTenantLookupUnavailable`, never
  read as no tenant. A header naming several tenants or a value that is not
  a tenant ID is refused, not guessed at. `CheckOrgTenant(orgTenant)` then
  checks the tenant setting: `organizations` admits any tenant, a tenant ID
  only itself, and a domain only the tenant its public OpenID configuration
  names (read with no client id, as `Accept` reads it); a refusal names both
  tenants, and a transient lookup failure is `*InfrastructureError`.
- `Reuse(owner, key, attemptID, tenant)` runs before either interactive
  flow and returns the bound username and whether it bound. A new-account
  attempt tries nothing. Otherwise the attempt moves to
  `trying_held_account` and, under the owner's lock, `reconcile` runs first,
  as for `Token`. The lock is held for that first look and then for each
  account in turn, never across the run, so the owner's other operations
  run between accounts; each account is read afresh against the cache
  stored then. The candidates are the owner's usable accounts whose cache
  entry is in the organisation's tenant or a binding of which records it,
  admitted by the tenant setting, most recent first by the later of
  `sso_accounts.last_sign_in_at` and the account's bindings' `updated_at`.
  An account recorded `needs_sign_in` is not tried: a recorded refusal
  stands until an accepted sign-in clears it. Each candidate gets MSAL's
  silent acquisition in that tenant. A provider refusal is recorded on that
  account through `Token`'s write (`MarkSSOAccountNeedsSignIn`) and the next
  is tried. A transient failure returns `*InfrastructureError` and stops,
  never falling through to an interactive sign-in. The first that serves is
  bound in one transaction: `upsertBinding` under the organisation's tenant
  (removing the key's static token), the account usable with any reason
  cleared, a renewed cache by compare-and-swap, and the attempt recorded
  `bound` with `reused`, which re-checks that the attempt is current. With
  no candidate the key is not bound and nothing is sent or written.
- Those steps run as Temporal work
  (`server/internal/temporal/workflows/forge_sign_in.go`).
  `ForgeSignInStartWorkflow` looks up and checks the tenant, recording it
  on the attempt (`SetSignInTenant`, read back by `SignInTenant`), tries
  `Reuse` unless the attempt asks for a new account, and then either
  prepares the browser address, ending at `awaiting_browser`, or requests
  the device code and waits on it. `ForgeSignInRedeemWorkflow` runs
  `RedeemStaged` after `StageCompletion`, then `AwaitRedemption` as a leg of
  its own, so the owner's lock wait never counts against the redemption's
  bound. Inputs, outputs and history carry
  the owner id, key, attempt id, flow, new-account flag, redirect URI,
  phase names and a device code's user code, verification address and
  expiry, never a secret or the tenant: each step names its attempt and the
  server reads the rest from the pending attempt. A step whose attempt is
  no longer pending (`CheckSignInPending`) fails non-retryably with the
  Diagnostic telling its person to sign in again. Every other failure is
  recorded on the key through `FailSignIn` with its Diagnostic. A cause
  `FailSignIn` could not write stays on the attempt in flight, and the
  workflow's retried fallback record writes it in place of its own generic
  one. The tenant lookup alone retries, and only a transient failure;
  every other step is single-shot. The reuse leg heartbeats under the house
  ceiling, since how many held accounts it tries is not known when it is
  scheduled; the core's HTTP client ends each request at MSAL's 30s
  request deadline whatever the leg's budget, so one stalled response never
  holds the owner's lock for it. The redemption's store leg takes the same
  shape: the lock wait behind another operation cannot be counted when it
  is scheduled. The device-code wait's bound is the expiry Entra returned
  plus the house margin. Open sign-in executions are on the restart
  inventory's server-wide listing, so a restart waits for them.
- Three routes drive a sign-in (`server/internal/api/forge_sign_ins.go`),
  beside `/forge-tokens`. `POST /forge-sign-ins/{host}` takes the
  organisation as `scope`, `flow` (`browser` with a loopback
  `redirect_uri`, or `device_code`) and `new_account`.
  `GET /forge-sign-ins/{host}?scope=` reports the key's current or latest
  attempt: its phase, whether it is in flight, the action its person takes
  (the authorization address while `awaiting_browser`, the user code,
  verification address and expiry while `awaiting_device_code`, both read
  from the attempt the process holds), and its outcome (the bound username
  and tenant and whether a held account was reused, or the failure
  Diagnostic). `POST /forge-sign-ins/{host}/complete` takes the scope and
  the redirect's `code` and `state`, stages them (`StageCompletion`) and
  dispatches the redemption. A redirect that carried Entra's `error` (and
  `error_description`) in place of a code, such as `access_denied` for
  declined consent, is posted the same way; `RefuseCompletion` checks and
  spends the state and records the attempt failed with Entra's reason,
  dispatching nothing. A state that is not the attempt's own, a
  repeat, or a completion for a replaced or restarted attempt is a 409
  carrying the core's Diagnostic. Every route answers synchronously and
  calls no external service; the caller follows the dispatched work with
  GET, and POST answers with the same status. Each route resolves, in
  order, the owner (`forgeTokenOwner`, solo and team alike), the host
  (`forgeHost`, shared with `PUT /forge-tokens/{host}`), the key's scope
  rule (`forgeTokenKey`) and the forge type: a host that is not Azure
  DevOps is a 422 (`forge_sign_ins.not_entra`) naming the piped
  static-token `hashd forge login`, before the registration is read, so
  such a host keeps the static-token login on a placeholder server. POST
  then refuses an unusable registration with the core's Diagnostic
  (`CheckRegistration`) and a redirect `ValidateLoopbackRedirect` refuses,
  so neither contacts Azure DevOps or Entra or dispatches anything, before
  `BeginSignIn` and the dispatch. POST holds the key's lock
  (`lockForgeSignIn`) from `BeginSignIn` through the dispatch, since the
  start terminates the key's open execution and an older login must not end
  a newer one's work, and both POSTs take execution admission before their
  first write, so a restart hold refuses a login or a completion with the
  attempt in flight unchanged and its state unspent. A completion body is
  screened before huma reads it (`screenSignInCompletion`), because huma's
  parse and validation errors repeat the body: only an application/json
  object with each member once and a string passes, and huma is handed its
  values re-encoded, never the request's bytes. A dispatch that fails is recorded as
  the attempt's failure. A failure `FailSignIn` could not record stays on
  the attempt in memory, and the key's next status read records it with
  its original reason, so an attempt whose work has ended never reads as
  in flight once storage recovers. Records and pending attempts are keyed by owner,
  so a caller reads and completes only its own. Removing a user terminates
  their open sign-in workflows after the removal commits and its local
  cleanup runs, outside `userRemovalMu`; `Revoke`'s drop has already
  forgotten their attempts. A restart ends every attempt in
  flight, which `ReconcileSignIns` records as failed, and its person runs
  the login again.
- `Revoke(tx, owner)` deletes the owner's sealed cache, bindings, account
  records and sign-in attempt records on the caller's transaction, leaving in the cache's place a row
  that holds no cache under a fresh id, so it can join another write such as
  a user's removal. It is local: no request reaches the provider, and the
  grants are forgotten, not revoked at Entra. It returns a function that
  drops the owner's in-memory state (its lock entry and the attempts in
  flight whose records it deleted; the core builds an MSAL client per
  operation and holds no token past one) and publishes the end of each such
  attempt, recorded `failed` on the caller's transaction since its record is
  gone, which the caller
  invokes only after a successful commit, like the eventbus `Record*`
  publishers. A rollback leaves the owner's sign-ins usable; after the
  commit every key of the owner, and of a later user given the same id,
  reports `*NoBinding`. `RevokeOwner(owner)` runs it in a transaction of its
  own. `Revoke` does not take the owner's lock, since the caller's
  transaction holds the system DB's one connection; an operation that read
  the owner's cache before the commit, or read no row, loses its
  compare-and-swap against that row and stores nothing, whenever it lands;
  a rollback takes the row away, so that `Accept` stands. A cache write for a
  removed owner stores nothing, checked in the write itself, as the other
  credential inserts are. The lock
  entry is dropped only once no operation holds or waits on it, so an
  operation in flight at revocation finishes before the owner's next one
  starts, and a refusal of the old grant never lands on a new sign-in.

`Accept` and `Bind` first resolve the registration and refuse with its
Diagnostic while it is unusable, before anything is written or sent. `Accept`
resolves it again inside its write transaction and refuses, storing nothing,
when it changed during the sign-in. `ClearKey` sends nothing to the provider and
does not read the registration, so an owner can still remove a credential
while it is unusable. `State` reads it only to record what a change makes of
the owner's accounts (see **Tokens**), and reports through an unusable one.
`Accept` and `Bind` refuse a personal Microsoft account and a tenant the
`sso.entra.tenant` setting does not admit, with a Diagnostic naming both
tenants, leaving the binding unchanged and nothing written. A domain setting
admits, for `Accept`, the one tenant Entra resolves the domain to, and for
`Bind`, the tenants its bindings record.

Records (`sso_token_caches`, `sso_credential_bindings`, `sso_accounts`,
`sso_sign_ins` in the system DB, beside `forge_tokens`):

- One MSAL token cache per (owner, provider), holding every account the owner
  signed in with across tenants. It is sealed with `cipher.Seal` under the AAD
  `sso_token_cache\0<owner, unowned as 0>\0<provider>`, built like
  forgetoken's `sealContext`, so a cache copied to another owner's row fails
  to open. The row records the client id the cache was built with; `Accept`
  over a cache built with another client id starts a fresh one.
- One binding per (owner, credential key): the account and tenant the key
  uses, and the tenant setting at bind time. It holds no token.
- One state per account: `usable` or `needs_sign_in`, with a `Reason` callers
  branch on.
- One sign-in attempt per (owner, credential key), the current or latest: its
  flow, phase and outcome (the bound username, tenant and whether a held
  account was reused, or the failure Diagnostic). It never holds a token,
  code, PKCE verifier, state value or cache bytes.

An account is in the cache only while a binding uses it. Replacing or removing
a binding removes any account no binding uses any more, in the same
transaction: from the cache (MSAL `RemoveAccount`, through the client id the
cache was built with, before export) and its state record. A binding whose
account has no state record reports needs-sign-in (`no_cache_entry`), never
"no credential".

#### One credential per key

An owner and credential key hold one credential: a static token in
`forge_tokens` or an Entra binding, never both. A static token stored through
`PUT /forge-tokens/{host}` replaces the key's binding: the handler calls
`ClearKey` with a write that stores the token, so the binding's removal and
the token land in one transaction, and its message names the replaced
account. A sign-in replaces a static token (STORY-0322): `Accept` and `Bind`
delete the key's `forge_tokens` row in the transaction that stores the
binding. `DELETE /forge-tokens/{host}` (`hashd forge logout`) calls `ClearKey`
with a write that deletes the token, so it removes whichever kind the key
holds. An account no binding uses any more is pruned from the cache, its
account record and memory in the same write. None of this contacts the
provider or reads the registration, so it works under the placeholder, a
malformed registration and an unreadable cache, which is left as stored.

`GET /forge-tokens` returns one redacted entry per key, ordered by key, with
its `source`: `static` for a `forge_tokens` row (host, scope, forge type and
when it was set) or `entra` for a binding. An Entra entry carries what the
core's `State` reports for the key: provider, tenant ID, account username,
account state, reason, the recorded refusal's error code and description, the
refusal sentence (`refusal_explanation`) for a `needs_sign_in` account, and
the last sign-in and renewal; its forge type is the one `PUT` would infer for
the host. Neither kind carries a token, a sealed column or cache bytes.

`GET /projects/{name}/forge-credentials` is the project credential list: the
same owner's state for each credential key the project's routable repos use
(a single-repo project's one repo is named for the project). Each repo's key
comes from `forge.CredentialKeyFromRemote` (its origin remote through
`forge.CredentialKeyFromURL`), the derivation forge operations use; a repo
whose key cannot be derived is listed apart, with the reason, and does not
fail the read. One row per key, ordered by key, names its repos, its forge
type (`forge.TypeFor` for the key's first repo in primary-first order, empty
when undecidable), `entra_backed` from `forgeHostEntraBacked`, the host rule
`forgeSignInTarget` refuses non-Azure-DevOps keys with, and a `state` of
`none`, `static`, `entra_usable` or `needs_sign_in`; account, reason, error
and `refusal_explanation` fields are copied from the key's `GET /forge-tokens` entry, so the redaction
is the same. The per-key routes (`/forge-tokens/{host}`,
`/forge-sign-ins/{host}`) stay keyed by credential key and take no project:
the project only names the keys. The read has no side effects: it reads the
stored credentials and each repo's local git config, serves no token, writes
nothing, emits no event and contacts no forge, identity provider or other
external service. Its Entra states come from the core's `ProjectedState`,
which runs `State`'s own reconciliation (a changed client id or tenant, an
unreadable cache) in a transaction it always rolls back and notifies no
change, so a key reads as `State` would report it while `GET /forge-tokens`
alone records the result.

A stored cache that fails to open (GCM authentication or a malformed envelope)
is recorded on every account of its owner as needs-sign-in with
`state_unreadable`, by whichever of `Token` and `State` first reads it, ahead
of any reason recorded before. `Bind` and `ClearKey` never overwrite that row; an accepted
sign-in replaces it with a fresh cache, and every other account of the owner
records needs-sign-in with that reason. A failed DB read is an infrastructure
error.

Each owner's writes take an in-process per-owner lock (owners never share
one), and every cache write is a compare-and-swap on the row's id and
version, so no write stores an older cache over a newer one or drops another
key's, account's or tenant's entries. A lost compare-and-swap fails the
operation. Nothing in the core logs, and neither its state nor its
Diagnostics carry token material or cache bytes.

### Tokens

`Token(owner, key, resource)` has four results, told apart with `errors.As`:

- an `AccessToken`, which reaches only the in-process caller (its `String`
  redacts the value);
- `*NoBinding`: the key is bound to no account; nothing is contacted;
- `*Refusal`: the account needs a sign-in, with its `Reason` and the
  provider's code (`error/suberror`) and description;
- `*InfrastructureError`: anything else, with stored state untouched, except
  that for a placeholder or malformed client id `Token` first commits
  `client_id_changed` (see **Client id change**).

Every error is or wraps a Diagnostic. The token comes from MSAL's silent
acquisition for the binding's account and tenant, on MSAL's own timing: a
valid cached access token is served with no request, and otherwise MSAL
redeems the refresh token. hashd sets no renewal margin, timer or retry. When
the cache MSAL exports differs from the stored bytes, the sealed cache and
the account's `last_renewal_at` are written in one compare-and-swap
transaction. `Token` runs under the owner's lock, so concurrent requests for
one owner share one renewal and a request arriving mid-renewal is served the
renewed token from the stored cache; owners never wait on each other.

The classification rule is `classifyEntra`'s (see **Entra provider**): a
`*Refusal` is recorded as needs-sign-in on the account, so every key bound to
it refuses from then on without contacting the provider, until an accepted
sign-in clears it. Network failures, 429 and 5xx leave every stored row as it
was and return as infrastructure errors for the activity retry policy. A
renewal never clears a recorded needs-sign-in. The reasons:

- `grant_invalid`: the refresh token is expired, revoked or otherwise invalid;
- `interaction_required`: Entra wants the person present (multi-factor or a
  policy prompt);
- `consent_required`: the person or their tenant's administrator has not
  consented to the app for the resource (AADSTS65001, 65004, 90094, 90095);
- `scope_invalid`: the requested scopes or the app's configured resource
  permissions need registration repair before another sign-in (`invalid_scope`
  and AADSTS70011, 650057, the resource not being in the app's configured
  permissions);
- `consent_or_configuration_required`: Entra reports either a mistake in the
  app registration or missing administrator consent, without resolving which
  (AADSTS650056, and partial grants);
- `no_cache_entry`: the cache holds nothing usable for the account, or the
  binding's account has no record;
- `refused`: any other OAuth refusal;
- `state_unreadable`: the stored cache cannot be opened, or MSAL cannot decode
  it. Either is the owner's whole cache, recorded on every account of the
  owner and never passed over for any other credential;
- `client_id_changed`: the cache was built through another app registration;
- `tenant_not_allowed`: the binding's tenant is outside the tenant setting.

`Token` and `State` first record what the registration in effect makes of
the owner's accounts, so a change is recorded by whichever reads it first and
stands if the setting returns; neither rule contacts Entra.

Client id change: when the cache row's client id differs from the one in
effect, the cache is never handed to MSAL, and every account whose owner's
cache differs records `client_id_changed`, replacing any reason recorded
under the old client id, whose refusals say nothing about the new one. An
unusable client id (the placeholder or a malformed hand edit) differs from
every cache; `Token` commits that record before it refuses. Every system
config write that can change `sso.entra.client_id` (a set, a reset of the
key and a reset of everything, `server/internal/api/system_config.go`,
through `ssocred.RecordClientIDChange`) records it on every owner in the same
request, with the value the write itself puts in effect (a reset puts the
placeholder), so the rule holds when the value changes and returns to an
earlier one with nothing read in between. The write records before
publishing the file, so a failure to record refuses the write with nothing
changed, and again after, for a sign-in that committed under the old value
in between. When publishing fails, the write puts back the accounts its
first record marked, unless a sign-in or another record changed them since
(a renewal is neither: it writes only `last_renewal_at`), so the client id
still in effect keeps the account states it had. It never rereads the file, so a write overtaken by another still
records its own transition. The rule is judged from the stored caches, so
writing the value a cache was built with records nothing. The record after
publishing closes the race with a sign-in in flight: `Accept` re-reads the
registration inside its transaction, and the system DB's one connection
serializes that transaction with the record, so either `Accept` sees the new
value and refuses or it commits first and the record covers its account.

Tenant change: a binding stays allowed when `sso.entra.tenant` is
`organizations`, equals its tenant ID, or equals the setting it was bound
under. Otherwise its account records `tenant_not_allowed`. It is judged only
under a usable registration, and the cache is never redirected to the new
one. An account already needing a sign-in keeps the reason first recorded,
`client_id_changed` aside, until an accepted sign-in clears it. A placeholder or malformed registration
refuses as an infrastructure error carrying the registration's Diagnostic,
before any request; an unbound key reports `*NoBinding` whatever the
registration.

### Company sign-in to hashd

A Team server can let people sign in to hashd itself with their Entra
account. It reuses the app registration above and the credential core;
there is no second OAuth library and no second token store. The routes are in
`server/internal/api/login_sso.go`, the Entra side in
`server/internal/ssocred/login.go`.

Settings, all system-only, set with `hashd config set` or on the Web's
Server > Company sign-in page (a server administrator's, in team mode):

- `sso.login.enabled` (default `false`) turns it on. One rule,
  `Server.ssoLoginReady`, says whether company sign-in can work: team mode,
  the credential store, a usable app registration whose `sso.entra.tenant`
  is one directory (a tenant ID or verified domain, not `organizations`), and
  `web.public_url`. Company sign-in is offered (the pre-authentication
  `GET /auth/methods`, the Web's button) only while it is on and ready; every
  `/auth/sso/*` route refuses naming what is missing; and setting
  `sso.login.enabled` to `true` is refused with the same Diagnostic while it
  cannot work, from the Web or the command line alike.
- `sso.login.password` is `all` (default) or `owner_only`. Under `owner_only`,
  while company sign-in is available, everyone but the owner is refused any
  way in other than their company account: a password sign-in
  (`POST /auth/login`), and redeeming an invitation by join link, with or
  without a password (`RefusePasswordUnlessOwner`). The invited person signs
  in with their company account, which activates them. A person already
  signed in still pairs their own clients. A password sign-in is checked
  after the password verified, so it tells nothing to someone without it.
- `sso.login.device_code` (default `false`) admits the device-code sign-in:
  `hashd login --sso --device-code`, and `hashd login --sso` where a browser
  cannot return to the machine. The CLI's browser sign-in needs no setting.

**Who a sign-in is.** Only a member of the configured tenant is admitted: the
account's home tenant (the `utid` half of its home account ID) must be that
tenant. Guests (B2B), accounts of other tenants and personal accounts are
refused. A first sign-in is matched to a user by its UPN
(`preferred_username`) against the user's email, ignoring case, and only to a
user bound to no other account. The `email` claim is never used: Entra neither
verifies it nor stops a user from changing it, so matching on it would let one
person sign in as another (nOAuth). The UPN is controlled by the tenant's
administrators and unique in the tenant. Users are never created at sign-in;
an admin invites the email first, and a pending invited user becomes active on
their first company sign-in, unless the invitation has expired
(`setup_key_expires_at`, checked in the activating `UPDATE`): then the sign-in
is refused, nothing is bound, and the person asks for a new invitation
(`hashd invite <email>` or `hashd admin user reset-key <email>`). The match binds the user to the account in
`sso_login_bindings` (home account ID `oid.tid` and tenant ID, one binding per
user, one user per account). Every later sign-in is matched by the binding
alone, never by name. A sign-in that matches no user, more than one, a user
bound to another account, or a removed user is refused with a Diagnostic.

**Browser flow.** hashd-web's `POST /ui/login/sso` asks the server
(`POST /auth/sso/begin`) for the Entra authorization address: authorization
code with PKCE, a state and a nonce, redirecting to
`<web.public_url>/ui/login/sso/callback`. The server holds the state in
memory, bounded (256 sign-ins in flight across both flows), single-use and
expiring after ten minutes. hashd-web keeps the state in a short-lived
`HttpOnly`, `SameSite=Lax` cookie scoped to the sign-in's routes and, on the
callback, refuses a state the browser did not begin (login CSRF). It then
forwards the code to `POST /auth/sso/complete`, which redeems it, checks the
ID token's nonce, the tenant and the account, resolves the user and mints a
bearer token as `POST /auth/login` does (description `sso: <email>`), which
becomes the Web session. The redemption is a synchronous network call inside
the request, before its one database write: a sign-in nobody waits for is
simply begun again, so nothing in it needs to survive a disconnect. Each
request to Entra is bounded by the Entra client's deadline
(`timeouts.ssocred.entra_msal_request_deadline`), and the request ends with
the client's wait (`timeouts.api.response_wait`).

**CLI browser flow.** `hashd login --sso` signs in in a browser on the
machine it runs on. It listens on `127.0.0.1` on a free port (`loopbackRedirect`
in `server/internal/cli`, the listener the forge sign-in uses too) and calls
`POST /auth/sso/begin` with that listener's `redirect_uri`
(`http://localhost:<port>/`) and a `client_challenge`: the S256 challenge of a
32-byte secret the CLI keeps in memory. The server admits only a loopback
redirect (`ssocred.ValidateLoopbackRedirect`, in the API and again in
`BeginLogin`) with a well-formed challenge, keeps the challenge with the
state, asks Entra for `prompt=select_account`, so the person sees which
account signs in, and answers when the state expires. The CLI prints the
hashd server it signs in to and the address, opens the browser, and waits for
the redirect as long as the server keeps the state, no longer. Its listener
answers only a GET to its own host name carrying the sign-in's state
(compared in constant time) and a code or an error; anything else gets a 400
and the listener keeps waiting. It posts `{state, code, client_verifier}` to
`POST /auth/sso/complete`. A state begun with a challenge completes only with
the secret whose S256 is that challenge (compared in constant time); any
other completion is refused and spends the state, as every completion does,
so a retry with the right secret fails too. Why: the completion is public,
the server holds the Entra PKCE verifier, and the code and state travel in
the localhost address, which another process on the machine, the browser's
history or a person persuaded to send it can see; without the client's
secret they would be enough for anyone to get that person's token. The Web's
flow sends no challenge and is unchanged; hashd-web binds its state to the
browser with a cookie. The flow can still be phished by persuading someone to
send the localhost address of a sign-in the phisher began, far harder than
with a device code. So the CLI never asks for that address to be pasted
back, the browser shows the account chooser, and the terminal names the
server. In an SSH session (`SSH_CONNECTION` or `SSH_TTY`, checked on every
OS) or where no browser can open, the browser would not return to this
machine: `hashd login --sso` says so and uses the device-code flow below,
which the server refuses unless `sso.login.device_code` is on, naming
`hashd login --sso` on a machine with a browser and that setting. That
refusal is the server's policy and answers 403, so the CLI adds no advice
about tokens; failures of the sign-in itself (Entra's refusal, an account
nobody invited, an expired or spent state, a wrong client secret) answer
401. The token is saved with the server the command used: `--server` or
`HASHD_SERVER_URL` becomes the saved server, as for a password `hashd login`.
The CLI adds its generic 401 help (re-join, `HASHD_TOKEN`) only to a 401
whose Diagnostic names no next steps of its own.
The browser page of a refused sign-in names no reason; the terminal shows the
server's Diagnostic.
The forge sign-in chooses a browser by the same SSH and no-browser rule
(`browserSignInUnavailable`).
The app registration needs nothing new: the `http://localhost` redirect under
Mobile and desktop applications, which the forge sign-in already requires,
admits any port.

**Device-code flow.** `hashd login --sso --device-code`, or `hashd login
--sso` where a browser cannot return to the machine, calls
`POST /auth/sso/device`, prints
the code and the hashd server it signs in to, and polls
`POST /auth/sso/device/wait`, which holds no longer per call than a held
connection may stay silent behind a proxy, the event stream's heartbeat
interval (`timeouts.api.sse_comment_heartbeat_interval`). A device
code is phishable: anyone who is sent one and enters it signs its sender in as
themselves. So it is off by default behind `sso.login.device_code`, the prompt
says to enter the code only after starting `hashd login --sso` oneself, and an
administrator who turns it on should pair it with an Entra Conditional Access
policy that restricts the device code flow (Authentication flows condition) to
the networks or devices that need it. Attempts are single-use, expire with
their code (of two overlapping waits on one attempt, one gets the account),
and share the in-flight bound with browser sign-ins. A refusal says Entra's
answer; only an outage reads as Entra being unreachable.

**Identity cache.** The sign-in's MSAL cache is sealed and stored in
`sso_token_caches` under the provider `entra_login`, keyed to the user, with
the same sealing and compare-and-swap as forge caches but apart from them, so
forge pruning and forge accounts never see it. It is written in the
transaction that binds the user and mints the token.

**Deprovisioning.** The housekeeping sign-in refresh has a participant
`sso_login` (`Server.verifySSOLogins`), and that sweep is its only clock: at
each sweep, for every active binding, it renews the account at Entra with a
claims challenge, which makes MSAL skip its cached access token and redeem
the refresh token, so Entra itself answers. A classified refusal that means
the directory ended the account (`invalid_grant`: disabled, deleted, password
reset, refresh token revoked; or consent withdrawn) ends the user's access in
one transaction: the binding is marked `revoked` with Entra's reason, every
bearer token of the user is deleted (which ends their Web sessions, whose
cookies carry one), the identity cache is deleted, and an `sso_login_revoked`
row is written to the system events store. After commit the event is
published to the server's administrators and a critical system alert
(`sso_login`), carrying Entra's reason, is raised for them. The revocation
matches the binding as the sweep read it (its `updated_at`), so a person who
signed in again in between keeps that fresh sign-in. A refusal that only asks for the person
(MFA, interaction required) and every infrastructure failure (network, 429,
5xx) end nothing; the sweep asks again next time. The same transaction closes
every other way in: unexchanged MCP authorization codes are deleted, the
user's setup key or join invite is withdrawn, and their browser connections
are revoked (device join grants, MCP pairings and grants and Telegram tokens
are `auth_tokens` rows, gone with the rest); after commit their pending
Telegram pairing codes are dropped and the revoked browser connections'
sockets closed. A revoked binding then blocks every new bearer token for the
user but the owner's, whichever path issues it (password, invitation,
Telegram, MCP, device join): every token is an `auth_tokens` row, and one
`BEFORE INSERT` trigger (`auth_tokens_sso_login_revoked_bi`) refuses it.
`DbError` turns the trigger's abort into the "Sign in with your company
account" Diagnostic, and the MCP token endpoint answers it as `invalid_grant`.
A password must not undo the directory's answer. Rows that existed before are
deleted by the revocation itself, so no older token outlives it.
The user row stays, so their work stays attributed, and a successful company
sign-in rebinds them and lifts the block. Removing a user deletes an active binding with the rest of
their sign-ins (`ssocred.Core.Revoke`) and keeps a revoked one, so neither the removal nor a later
invitation lifts the directory's refusal; the sweep reads only active bindings of users still on the
server (`ListSSOLoginBindingsToVerify`), so it never asks about a removed user's kept binding. A person who only ever signs in with a
password has no binding and is not checked against the directory.

**App registration.** Company sign-in uses the same app as forge sign-in. Add
the redirect URI `https://<web host>/ui/login/sso/callback` under the **Mobile
and desktop applications** platform, the public-client platform whose codes
are redeemed without a client secret (a **Web** platform URI would demand
one; the registration has no client secret, and PKCE protects the code), keep **Allow public client flows** set to Yes, and set
`web.public_url` to `https://<web host>`. The sign-in asks for `openid`,
`profile`, `offline_access` and `User.Read`.

### Forge credentials

This section is core's choice of credential. What a backend does with the
one it is given: [FORGES.md](FORGES.md), section 8.

`resolveForgeAuth` (`server/internal/api/forge_credentials.go`) is the one
place that chooses a forge credential. For a forge type with an Entra
resource (`azuredevops`, `ssocred.ResourceAzureDevOps`, mapped beside the
resolver), it first asks the core whether the item's owner has bound the
credential key, in solo and team alike, reading the binding without
acquiring a token. A bound key's binding is its only credential: no
CLI login, stored token, other key, other owner or unowned credential stands
in for it. Solo puts the binding ahead of its CLI login because the operator
bound the key to choose that account, and the host's own login is the
substitute the ruling excludes. A failure to read the binding is
`forge.credentials.read`, never a missing credential.

The resolution carries no token. Each forge API call asks the core for one at
the time of the call, with that call's context, inside the handler or
activity making it, so a long operation never carries a token past its
expiry.

A `*Refusal` reaches REST as the core's needs-sign-in Diagnostic, wrapped to
name the owner and the sign-in command for the key and keeping the core's
help, with a 422 (`statusOfCause`), whether it is raised resolving the forge
or partway through a handler's forge calls (`forgeResolutionError`). An
`*InfrastructureError` is a server error carrying its own Diagnostic on REST,
and an activity retry in a workflow.

That wrapper (`forgeSignInError`) classifies the refusal `forge.needs_sign_in`,
as its Diagnostic's failure code and as the `failure_code` data key, beside
the core's `reason`, `username`, `home_account_id` and `tenant_id` (account
identifiers only, never a token, code, verifier or cache bytes) and its own
`host` (the credential key), `owner_id` (null for the unowned owner) and
`owner` (the owner's handle). Its help adds storing a static token for the
key to the sign-in command. A run's activity carries it as the non-retryable
`mergeflow.CredentialRefusedErrType`, and the run's `run_failed` keeps that
data whole (`credentialFailureData`), so the standing error's facts name the
owner, key, account and reason. At provisioning, `RunnerProvision` and the
placed path's `RunnerFailWorkspace` hand the refusal to the provisioning
failure writer (`runflow.FailProvisionWorkstream`) with that payload, so
`provision_error` stands. The writer adds that write's occurrence token to the
payload (`provision_error_occurrence`), and the `provision_error` row is served
with the classified `run_failed` record naming it
(`classifiedProvisionFailure`), read by that occurrence
(`GetProvisionFailureEvent`, `ListProjectProvisionFailureEvents`) rather than
from a window of recent events: a run that ends at provisioning usually has
no `runs` row to find its record by (only a sign-in retry intent writes one),
and newer events must not evict it. A
project command refused this way (`commandcred.CommandCredentialUnavailable`)
keeps the sign-in Diagnostic's data, its code included.

For keys without a binding, and every other forge type, a workstream's forge
operation (`ForgeFor`, `ForgeForWorkstream`, `ForgeForOwner`; resolution
scope `forgeScopeOwner`) uses the story owner's stored token alone, in
solo and team alike, so it acts as the same person as the workstream's git
operations. The host's forge CLI login is never consulted for it: that login
is whoever last signed in on the host. A workstream with no owner is refused
(`ForgeOwnerRequired`) in both modes rather than reading the unowned
namespace; an owner with no token is refused with `ForgeCredentialMissing`;
and a solo server without its credential store refuses with
`ForgeTokenStoreReady` instead of using the CLI unchecked. The runner
credentials route's forge credential follows the same rule. The project-level
forge feedback route (`forgeForProject`) and project clone
(`resolveCloneToken`) belong to no workstream and keep `forge.ResolveAuth`'s
precedence: the CLI login, then the stored token, in solo; the stored token
alone in team.

Every AI stage gets hashd-read; its PR/MR tools read the project's forge
through hashd-server as the run's owner (`Server.ForgeFor`), and no forge
credential reaches the agent's environment. The launcher adds the server to
every launch that names a project (`mcpServerDefinitions`,
`server/internal/agents/mcp_config.go`), chat included; only chat's is bound
to a conversation.

Git network operations against origin take the owner's stored credential.
`GitCredentialForWorkstream`, beside `ForgeForWorkstream`, resolves inside
the worker activity for the linked story's owner through
`GitCredentialForOwner`, the one choice the server's own invocations and the
runner credentials route share. Given the URL one git invocation reaches, the
URL's own transport picks the credential (`forge.RemoteTransport`): for an
SSH remote (`git@host:path`, `ssh://`) the owner's SSH key for the URL's key
(`forge_ssh_keys`, `hashd forge login ssh`), with the host key pinned when it
was stored, and never an HTTPS token or sign-in; for an HTTPS remote the
owner's sign-in when the key is bound (`signInSource`, shared with
`resolveForgeAuth`), whose refusal is the answer and is never passed over,
otherwise the owner's stored token, sent as HTTP Basic under the user name
the forge documents (`forge.GitTokenCredential`; GitHub refuses an empty
one). An owner with neither for the URL's transport is refused with
`ForgeCredentialMissing` (`forge.credentials.missing`), naming the command
that stores the one the transport takes. A destination that cannot carry a
forge credential -- a plain `http://` remote, which would carry it in
cleartext, or `git://` -- is refused before git runs
(`forge.credentials.uncredentialed_transport`; a runner asking for one is
refused earlier, `runner.credentials.uncredentialed_transport`), as is an
HTTPS or SSH URL naming no forge credential key
(`forge.credentials.unkeyed_remote`),
and a server without its credential store with `ForgeTokenStoreReady`'s
refusal. A forge CLI's login is never chosen, and the choice never refuses
for a forge that is not configured or detected. A destination reached
through the local filesystem (an absolute path or `file://`,
`runnerworkspace.LocalTransport`, or a relative path as git keeps one
configured: no `://`, and no colon or a slash before the first one, git's own
rule, so every scp-like address, an unreadable one included, is SSH and
refused) takes no credential and runs locally; it is the resolver's only nil answer. Every other destination needs an acting person:
a nil owner is refused with `ForgeOwnerRequired`
(`forge.credentials.owner_missing`) in solo and team alike, before any
credential store or binding is read, so git never resolves the unowned
namespace, and no workstream, story or recorded initiator ever falls back to
the host's git configuration. Each refusal travels as the
invocation's `GitResult.CredentialErr`, a non-retryable credential failure
carrying the whole Diagnostic. The merge cores take it as
`mergeflow.Deps.RemoteAuth`, and the runner's as `runflow.Deps.RemoteAuth`,
each through its `Deps.Remote`. The merge, PR and resolve fetches, pulls,
`ls-remote` calls and pushes, and the runner's -- the provisioning base fetch,
the merge gate's and its rebase leg's fetch, the commit stage's auto-push, the
implement checkpoint's publication check and the final review's base fetch
(`mergeflow.FetchOriginBranch`, passed in as `review.StageParams.FetchBase`) --
run through `mergeflow.RunRemoteGit` (`RunRemoteGitOn` for an invocation
addressing a URL, or reading stdin), which chooses each invocation's credential in its
own checkout (`gitnet.SelectCredential`): from the push URLs for a push, the
first fetch URL otherwise, and for a pull naming no repository the remote its
branch follows, a configured remote or a repository URL. Those URLs are read
both with the server's inherited git configuration and with it removed, as an
authenticated child runs; where a bound key is involved and the two reads
differ, the invocation is refused. The chosen source authenticates only the
URL it was chosen for (`gitnet.AuthenticateSelected`): a destination that
changed after the choice is refused, and the git child runs fixed to that URL
(its remote's URL list reset, through command-line config, to a
per-invocation alias rewritten to the URL, which needs git 2.46 or later;
that support is checked on a throwaway remote before the source is asked, and
an older git refuses the invocation), so
a destination changed later is never reached with its own credentials in the
binding's place. A bound pull that names no repository names the remote it
was chosen for, so a branch's upstream changed after the choice makes git
refuse the pull rather than follow it. For a bound
key, each git invocation asks the source for its own credential
(`gitnet.Authenticate`), which reaches git only through the child
environment: never argv, repository config, the remote URL or a file. An
Authorization value authenticates only an HTTP(S) remote: inherited
credential helpers, askpass programs, URL credentials and extra headers are
neutralised, and an SSH, `git://`, file or userinfo remote is refused before
the source is asked. An SSH key (`gitnet.SSHKeySource`) authenticates only
an SSH remote: the invocation's ssh is `GIT_SSH_COMMAND` (which outranks
`GIT_SSH` and `core.sshCommand`) with `-F /dev/null`, so no ssh configuration
of the host's is read; its only identity is the key, served from memory by a
throwaway agent this process runs for the one invocation, which only lists
and signs (`signingOnlyAgent`) on a socket in a private directory, beside the
public key and a known_hosts holding only the pinned host key, with
`StrictHostKeyChecking=yes`, `HostKeyAlgorithms` limited to the pinned key's
types and `BatchMode=yes`. The private key never touches disk, and
`NetworkAuth.Close`, which every caller defers past the child's exit, removes
the key and the directory. The host's agent, `~/.ssh` keys and known_hosts
and `gh` login are never used. A nil source, which the server's resolver
answers only for a local-filesystem destination, keeps git's argv and
environment exactly as before.

Credentialed URLs are also refused up front, before any side effect, through
one shared check (`gitnet.RefuseCredentialedURLs`, HTTP 422 with
`config.credentialed_url`) that shares URL parsing with
`authenticatableRemote`. A URL is credentialed when its userinfo carries a
password on any scheme, or when it is `http`/`https` with any userinfo
(candidates whose authority contains `@` and fail to parse fail closed); SSH
login names (`ssh://git@host/path` and scp-style `git@host:path`) are accepted.
The check runs at `POST /ingress/clone` (`clone_url`),
`POST /projects/{name}/set-remote` (`url`), `POST /projects` (every raw
configured fetch and push remote on the registered repo, and on each repo in
`repos` for multi-repo projects, read without `insteadOf` expansion),
`POST /projects/{name}/repos` (the repo's raw configured fetch and push
remotes), `PUT /projects/{name}/config`, `PUT /config`, and
`PUT /projects/{name}/config/batch` (walking scalars, lists, and maps
recursively so a credentialed value writes nothing). The refusal names the
input and shows the URL with userinfo stripped (never the credential), with
help lines in order: (1) the corrected URL without userinfo, (2)
`hashd forge login` for a forge credential, and (3)
`hashd project env set <NAME> --secret` for any other credential. Project env
entries are not checked and are where non-forge credentials belong.

The host key is pinned at `hashd forge login ssh`: the server reads the key
the forge's SSH host presents on port 22 (`forge.ScanHostKey`, trust on
first use; `ssh.dev.azure.com` for an Azure DevOps organisation,
`forge.SSHHostFor`) and prints its fingerprint for the person to check
against the forge's published ones. The private key, generated on the server
(ed25519) or piped in, is sealed to the owner, the credential key, the SSH
host and the pinned host key, so none of those can change in the row without
the key failing to open. An SSH key stands beside the key's token or sign-in,
which the forge's API still needs, and `hashd forge logout ssh` removes only
it.

A runner gets the same credential through one call, `POST
/runner/assignments/{id}/credentials`: a `git` request for a URL with the
origin's credential key answers `authorization` for an HTTPS URL or `ssh`
(`private_key`, `known_hosts`) for an SSH one, and a `forge` request answers
the forge API credential of the assignment's origin (`forge_type`, `host`,
`method` `token` or `sign_in`, `secret`), never a CLI login. The runner's
resolvers are `runnerconnect.GitResolver` and `runnerconnect.ForgeAuth` (for
`forge.NewAuthenticated`, whose sign-in source asks the route on every call);
from there git and forge code run on the runner exactly as on the server. A
credential the owner has not stored is refused (`forge.credentials.missing` for
`git`, `runner.credentials.forge_unbound` for `forge`) with the command that
stores the one the transport takes, `hashd forge login ssh --host <host>` for an
SSH origin. An `mcp` request (`{"mcp":{}}`) names nothing: a name or URL a
runner sends is never a grant. The server checks the project's
`mcp.project_servers` setting, reads the assignment's pinned `.mcp.json` itself
from its own clone at the workstream's `base_sha` without fetching, validates
every auth-bearing definition, opens the stored work owner's personal `mcp`
account for each exact pinned URL (raising the same per-server omission notice
when an account is missing or unusable), and answers the granted headers and
omissions uncached (`Cache-Control: no-store`) alongside the stage's other
credentials. The runner (`RemoteStagePort.agentHost` -> `OwnerAuthMCP`) opens
its per-attempt loopback proxy from those grants (`runnerconnect.ResolveOwnerAuthMCP`),
holding each header value only in that attempt's proxy memory (never journalled,
written to a stage record, or put into a Diagnostic). MCP traffic goes straight
from the runner to each pinned upstream over the runner's own network with
standard TLS verification, so a remote runner needs network reach to every
owner-authenticated MCP server it uses.

Local projects (a successfully inspected configured repository with no `origin`)
use that repository on the hashd server as the runner's origin. The stable
locator is `http://hashd.invalid/runner/git/<project>/<repository>`; it is a
logical identity, never a public hostname or a filesystem path. The existing
assignment credential exchange, or a pending conflict-view fetch grant, answers
`server_git`. Per Git invocation, a loopback-only forwarder requires a random
capability and relays through the paired Go client's existing pinned transport,
adding the runner credential and assignment/request identity. Git never handles
the server's TLS or the runner secret. The invocation closes the forwarder;
clone persists the logical locator, and subsequent fetch/push uses the same path.

The runner Git transport family `/runner/git/{project}/{repository}` streams
Git's smart-HTTP discovery and stateless upload-pack/receive-pack. Admission
checks the exact assigned project and repository (including archive's selected
REQS repository), owner, placement, execution and existing deadline. Forwarded
conflict grants permit upload only and end when the request closes. Receive's
private executable hooks check the fence in pre-receive and again at the
prepared ref transaction. Each short DB transaction closes before returning
to Git; no project writer is held across the Git subprocess. Default and REQS branches accept
fast-forwards only; the story branch retains Git's ordinary lease-based rewrites.
Invocation-only `receive.denyCurrentBranch=updateInstead` preserves a dirty
configured checkout by refusing the push. No user repository config is changed.
If authority changes after pre-receive and the prepared check refuses,
Git may already have updated the checkout. The ref is refused and that residue
is preserved. The Git refusal names the project and branch and tells the operator
to inspect and commit or reset the differing working tree themselves; hashd
never repairs it automatically.
There is no same-box seeding or synchronization implementation beside this path.

The REQS sync in `reqs` (`syncReqsRepo`) takes the writer's resolver: with
one that binds the URL origin's fetch reaches (`reqsRemote.run`), it fetches the checked-out REQS branch from origin by an explicit
refspec (`fetch origin -- +refs/heads/<branch>:refs/remotes/origin/<branch>`,
`gitnet.OriginBranchRefspec`, in `reqsRemote`) and compares with and
fast-forwards to that fetched ref, never following git's remote selection or
the branch's configured upstream, so the URL its credential is chosen for through
`gitnet.SelectCredential` and `gitnet.AuthenticateSelected` is the one it
reaches. A bound URL runs under `git.network_timeout` with the controlled
environment replaced and the value redacted from git's output; a credential
failure is returned as itself. Without a resolver, or for a local-filesystem
origin, the only URL the server's resolver answers no source for, the sync's
bare `git fetch` is unchanged, as git's own configuration selects the remote
and refspec; a network origin the owner has no credential for is refused,
never fetched bare.

A REQS write given a resolver (`CommitReqsOptions.Credentials`) pushes, and
fetches for a push-retry replay, the same way. Each push and fetch decides
when it runs, from the binding of the URL that command reaches on origin
alone: with a source, it names origin and the checked-out branch explicitly
and is authenticated by it; with none -- no resolver, or a local-filesystem
origin -- it is the bare `git push` or `git fetch` it was before. A network
origin the owner has no credential for is refused as a credential failure,
never pushed or fetched bare. What is unpublished -- what the drain pushes and what a
failure reports -- is measured against the push's destination: for a push
naming origin, `refs/remotes/origin/<branch>` (all of HEAD's history before
that ref was ever fetched; another branch holding a commit does not count),
not the branch's upstream; for a bare push, the upstream, as before. On a credential push failure the commit stays, in every
mode, `RollbackOnPushFailure` included: no rollback, revert, reset or clean of
the commit; only the one REQS file's working-tree revert runs. The failure is reported unpublished
(`reqs.UnpublishedSource`) with its branch and the SHA of every commit its
destination lacks, read from git, never from error text, and has the credential
failure as its cause, so `errors.As` still reaches the `*ssocred.Refusal` or
`*ssocred.InfrastructureError`. `forgeCredentialFailure` adds those facts to
the sign-in or infrastructure Diagnostic it answers with. The next REQS
write's push or drain publishes the kept commits.

Any other push failure in `RollbackOnPushFailure` mode, and an overlapping WIP
marker found by the push-retry replay, roll the write's commit back
(`rollbackFailedPushCommitIfOurs`), and only when HEAD is still that commit.
The rollback removes only what the write itself added: `git reset --keep
HEAD~1` drops the commit and keeps uncommitted changes outside its paths (one
to a path the commit changed refuses the reset and keeps the commit). The
reset itself removes a REQS file the commit added; nothing is cleaned beyond
it, and nothing repo-wide runs: untracked files and directories the write does not own in the shared
REQS checkout survive, including when a killed push-retry rebase abort has
left the rebase unfinished, which the next REQS write refuses on.

The REQS writers that pass a resolver, and whose binding each uses:

- A story's terminal-transition WIP cleanup (`reqs.CleanupWipMarkersForStory`,
  from `cleanupWipForTerminalTransition`) authenticates its sync and push as
  the story's owner (`GetStory(...).UserID`, through
  `Server.gitCredentialResolver`). The transition has already committed, so a
  failure is logged, not returned, with its whole Diagnostic
  (`wipCleanupFailureText`: `forgeFailureText` for a sign-in or
  infrastructure failure, every Diagnostic in the chain for a gitnet refusal
  of the remote, and each of several joined failures in turn): title,
  explanation, every help line and the commits left unpublished. A credential
  failure of its sync is reported too, joined to any later failure and beside
  what it did from the local checkout, since origin was not read. It is not
  retried; the next REQS write drains them.
- The plan reconcile and housekeeping WIP sweep (`reqs.CleanupTerminalWipMarkers`,
  from `cleanupTerminalWipMarkers`) authenticates per owner group. It commits
  once per owner of the terminal or missing stories whose markers it sweeps,
  in owner-id order, each group synced, committed and pushed under that
  owner's binding (`Server.gitCredentialResolver`). Ownerless markers (an
  unowned or deleted story) go in the first group. A group whose push its
  credential stops keeps its commit, and the later groups still run; the next
  group's push carries it. An ownerless-only sweep commits locally
  (`CommitReqsOptions.LocalOnly`) with no sync and no push, and is reported
  with its SHA and branch as unpublished, for the next owned REQS write to
  drain. Each group runs under its own cleanup deadline, so an earlier
  owner's slow sync or push cannot spend a later owner's. A group counts as
  healed, and its burns are recorded, only when HEAD shows its commit. Each
  failing group is logged with its whole Diagnostic (`wipSweepFailureText`),
  and neither path retries or waits.
- Gitleaks allow/remove require `--workstream <story>` and commit only
  `.gitleaksignore` on that story's assigned repository branch, on its runner.
  The narrow `gitleaks` stage runs under the existing checkout-operation
  singleton (`resetworktree:{project}:{workstream}`), execution ownership and
  runner workspace exclusion. It records the requesting user, repository and
  story through the shared commit-intent protocol. Hooks run once under the
  configured commit-stage budget; explicit retries settle earlier intents
  before making another commit. It does not fetch, push or pass the merge gate.
  `project gitleaks init` remains a control-repository initializer using
  `reqs.BeginDocumentCommit` and the requesting user's credential resolver.
  Existing misplaced ignore files are left untouched.
- Every hashd push scans all outgoing commits before publication; the merge
  gate uses the same scanner over every commit since the branch's merge base.
  Removed-at-tip secrets and merge-commit resolutions are included. Scanner
  failure refuses the push, including archive publication that bypasses the
  repository hook. The shared policy uses the checkout's `.gitleaks.toml`,
  unless `GITLEAKS_CONFIG` or `GITLEAKS_CONFIG_TOML` overrides it in gitleaks'
  native precedence. Gitleaks resolves and validates extended-file contents at
  scan time; hashd neither parses them nor fingerprints the extension chain.
  A rejected policy is a failed scan retaining gitleaks' own message.
  Its complete scan report crosses the runner boundary in
  an issued artifact slot and is installed only with an accepted result.
  `gitleaks list` reads this retained evidence without a checkout: run,
  repository, branch, head/base, scan outcome, captured findings and ignore
  entries at scan time. Missing, incomplete, not-reached and retired evidence
  are not an empty successful scan. Allow carries the selected report identity
  and rechecks its head, finding contents and policy/ignore snapshot under the
  owned write; remove checks the current ignore entry and needs no finding.
  Neither operation changes an old verdict: the next scan establishes it.
- A merge gate stopped by findings records a standing Diagnostic whose facts
  name each finding by file, line, rule and commit, never its snippet or
  match, so CLI, TUI and Web show where it is without reading the report. An
  allowed fingerprint covers one occurrence; the explanation points a value
  repeated across files at an allowlist entry in the checkout's
  `.gitleaks.toml`. The accept action (`gitleaks_allow`, above) is offered
  in the Web workstream page's actions and in the TUI workstream detail
  footer (lower-case y, its findings listed by file, line, rule and
  commit), each posting the same `allow` route the CLI uses; the person
  who reviewed a finding no longer has to leave the page or the terminal,
  and continues with the run verb, whose next scan establishes the
  verdict.
- A whole-repository accept (`whole_repository: true` on the same `allow`
  route; `hashd project gitleaks allow --whole-repository`) covers the
  finding's value wherever it appears, not one occurrence. It is offered,
  as the row's `repository_choices`, for a finding whose scan recorded
  `policy_source` `.gitleaks.toml` or `builtin` and whose finding carries
  the value the scanner reports as the secret (`gitnet.GitleaksValueAcceptable`,
  the one rule for the row, the route and the runner); reports recorded
  before values were kept need a fresh gate run. Any other request is
  refused with `gitleaks.allow.whole_repository`. The runner appends one
  `[[allowlists]]` table to the checkout's `.gitleaks.toml` -- `regexTarget
  = "secret"`, one anchored, escaped regex of the value and the reason as a
  comment. When the file is missing, the accept creates it holding only
  `[extend] useDefault = true`, so the built-in rules stay in force, and
  that entry; the `init` default with its Go-specific allowlist is written
  only by `hashd project gitleaks init`. The candidate must load in the bundled scanner before the
  checkout is touched; a file that cannot take the entry (a deprecated
  single `[allowlist]` table) is refused and left unchanged. There is no
  "already accepted" answer: the runner has proven the file is the policy
  whose scan still reported the value, so it holds no effective entry for
  it, and a replay of a landed accept is recovered from its commit intent.
  Once the checkout's policy (source and digest, read on the runner with
  its `.gitleaksignore`) differs from the scan's, the `gitleaks_allow` row
  is unavailable and says to run the merge gate again, because the runner
  refuses every accept from that scan. It is otherwise the one-finding
  accept: same runner operation, checks, recorded path-limited commit,
  acting user, retry token and lifecycle lock. The value is stored only in
  the retained report and written only into `.gitleaks.toml`; the gitleaks
  read, the row, Diagnostics, events, commit messages (`Gitleaks allow
  (whole repository): <fingerprint>`) and logs never carry it.

Discovery's REQS sync (`reqs.SyncCheckout`, from `pm.RunDiscoveryAgent`)
authenticates as the requesting user (`resolveActingUserID`, recorded as
`DiscoveryInput.RequestedBy`) through `Server.gitCredentialResolver` on every
agent attempt. An older run with no recorded requester passes a nil owner,
which the resolver refuses with `forge.credentials.owner_missing` for any
network destination. The requester's credential is chosen as on every other
owner-bound path: the sign-in for a bound HTTPS key, otherwise the stored
token, the stored SSH key for an SSH origin, and a refusal
(`forge.credentials.missing`) when the requester has none. A sign-in refusal ends the
run with its whole Diagnostic on `discovery_failed`; it is not reported as a
requirements refresh failure. An infrastructure failure retries under the
agent leg's policy. Any other outcome of that sync (`*reqs.SyncOutcomeError`)
ends the run the same way, before REQS is read or the agent runs, with a
`discovery.reqs_refresh` Diagnostic on `discovery_failed`.

Egress set-remote (`reqs.SetRemote`, from `POST /projects/{name}/set-remote`)
authenticates its pushes as the requesting user (`resolveActingUserID`,
through `Server.gitCredentialResolver`; the forge type falls back to the one
the remote URL names). Each of `push --all origin` and `push --tags origin`
asks `gitnet.AuthenticateRemote` first: a bound key's push runs with that
binding's Authorization alone, the controlled environment replaced and the
value redacted, and the static or CLI token `resolveCloneToken` picks is not
sent; an unbound key's push carries that token exactly as before. This is
the one caller for which the resolver's missing-credential refusal
(`forge.credentials.missing`) reads as an unbound key: set-remote is project
onboarding, not a workstream operation, and its forge authentication is
outside the owner's-credential-only rule, so it keeps its token fallback
(recorded at the call site in `egress_dispatch.go`). Its
https-only check, private-host check (`assertRemoteHostAllowed`) and network
guard stay in force for both, and the guard is proxy-aware: every CONNECT
git makes -- the remote and each redirect target -- selects direct or
proxied access with net/http's own environment matching
(`http.ProxyFromEnvironment`: the same `HTTPS_PROXY`/`https_proxy`
precedence and `NO_PROXY` rules the server's other HTTPS requests follow,
never a second matcher; `ALL_PROXY` is no rule). Direct access keeps the
resolve-check-pin dial; a proxied destination is refused only for what the
local resolver can see -- a non-public literal, or any non-public address
in the local resolution, `isNonPublicIP` unchanged, while a name that
resolves to nothing locally is allowed because the upstream proxy resolves
it -- and its tunnel is requested from the upstream proxy by the remote's
original name and port, carrying the proxy URL's credentials, over `http`
or `https`; git's CONNECT is acknowledged only after the upstream grants
the tunnel, git keeps end-to-end TLS with the remote's own name, and no
failure falls back to a direct connection. The upstream proxy determines
the final address a name resolves to: the local checks stay in force but
cannot pin it. The same matching makes the private-host check proxy-aware
(`project.remote.unresolvable` stays the DNS-failure refusal of the check before git starts, when no proxy applies,
a non-public destination stays `project.remote.forbidden_host` wherever it
is discovered, the preflight and the guard's own 403 alike). The SSRF proxy
rides into the authenticated
child as a command-line config entry (`gitnet.Child.Config`, read before
gitnet's own entries) rather than a leading `-c`, which gitnet refuses, and
global and system git config stay pointed at `/dev/null`. The credential is
chosen and validated under the environment the guarded child actually
receives (`gitnet.Child.Environ`): the server's own environment with every
proxy variable removed -- `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY` and their
lower-case forms, plus `ALL_PROXY`/`all_proxy` -- so libcurl cannot honour a
`NO_PROXY` past the forced `http.proxy`, no second, unguarded route reaches
git, and a host-level rewrite the push ignores still cannot choose another
key's binding, or none, for the URL the push reaches; only the guard reads
the proxy setting and holds the upstream proxy's credentials. A guard
failure -- an upstream tunnel refusal, a 407
from the proxy, an unreachable or unsupported proxy -- is the reason in the
clone and push failure Diagnostics (`project.ingest.clone_failed` /
`project.egress.push_failed`), the proxy named with its user name and never
its password (STORY-1008's redaction). A
credential failure is `SetRemote`'s error as itself, not
`project.egress.push_failed`, and the handler answers it through
`forgeResolutionError`: the sign-in Diagnostic for a refusal, 500 for an
`*InfrastructureError`. The remote stays set.

The workstream git operations that pass a resolver, each as the linked story's owner (ws.UserID, through Server.gitCredentialResolver):

- `removeWorkstream`'s forge cleanup: the remote branch `ls-remote --heads
  origin <branch>` probe and its `push origin --delete <branch>`, both through
  `mergeflow.RunRemoteGit` under `git.network_timeout`. A credential failure
  there stays a nonfatal cleanup warning, rendered by `forgeFailureText` (the
  sign-in Diagnostic for a refusal), and removal completes.
- `branchForkPoint`, the base fetch that reset and replan share through
  `resetWorktreeToBase`: its
  `runflow.CurrentBaseCommit` read of origin's base runs as the workstream's
  owner under `git.network_timeout`. A credential failure answers through
  `forgeResolutionError` (the sign-in Diagnostic at 4xx for a refusal, 500 for
  an `*InfrastructureError`), not as a fork-point refusal, before `git clean`
  or `git reset --hard` touches the worktree. When reset or replan closed a
  parked run first, `parkedRunAfterCloseError` adds that closure to the
  credential Diagnostic as a fact rather than reframing it.
- Explicit checkpoint/full reset and replan observe origin as the workstream
  owner before changing the checkout, ask the existing PR rewrite rule, and
  publish the reset target through the shared explicit force-with-lease path.
  The runner's reset stage asks the rule with `requested` set only for
  `commitrecord.OperationReplanDiscard` (`runWholeResetWorktreeBody`), so a
  person's review does not refuse a replan's publication while a failed or
  incomplete PR read still does (`reset.rewrite_refused`); reset, checkpoint
  reset pass `requested` false and stay review-protected.
  A rewrite refuses while another open workstream's recorded target branch
  uses this story branch as its base. Reset events retain the old origin SHA.
  The checkpoint backup and full-reset lease receipt retain that original
  lease across retries, refusing an intervening remote tip unless it already
  equals the reset target. A full-reset receipt is retired only against its
  committed reset/replan event, through runner receipt cleanup.
  Credential failure refuses before the backup ref or worktree is touched.
  Retry soft-reset still refuses published agent-attempt commits.
- `readPRThreads`' origin fetch, the `fetch origin <branch>` that freshens
  the tracking ref after the PR threads read (shared by GET
  `/workstreams/{id}/pr/threads` and reject's thread read), through
  `mergeflow.RunRemoteGit` under `git.network_timeout`. A credential failure
  is surfaced through `forgeResolutionError` (the sign-in Diagnostic at 4xx
  for a refusal, 500 for an `*InfrastructureError`) instead of skipped; any
  other fetch failure stays best-effort and the threads are served against
  the existing tracking ref.
- `previewMergeConflicts`' optional fetch, the `fetch origin <refspec>` of
  the target branch behind GET `/workstreams/{id}/conflicts/preview`, as the
  story owner through `mergeflow.RunRemoteGit` under
  `conflictPreviewFetchTimeout`. A credential failure is surfaced through
  `forgeResolutionError` (the sign-in Diagnostic at 4xx for a refusal, 500
  for an `*InfrastructureError`) rather than reported as `FetchFailed`; any
  other fetch failure still sets `FetchFailed` and the preview reads the
  last-known tracking ref.
- `inspectConflictInfo`'s optional fetch, the `fetch origin main` behind GET
  `/workstreams/{id}/conflicts`, as the story owner through
  `mergeflow.RunRemoteGit` under its 5-second bound. A credential failure is
  surfaced through `forgeResolutionError` rather than reported as
  `GitProbeFailed`; any other fetch failure still sets `GitProbeFailed`. The
  snapshot's call passes `fetch=false` and makes no network call.
- `tryClearBaselineGate`'s origin refresh (`refreshBaselineBase`), the `fetch origin <refspec>` of
  the target branch before a baseline-blocked run dispatch rechecks whether
  the base moved, as the story owner through `mergeflow.RunRemoteGit`
  under `git.network_timeout`. A credential failure refuses the dispatch
  through `forgeResolutionError` (the sign-in Diagnostic at 4xx for a
  refusal, 500 for an `*InfrastructureError`) and clears nothing in the
  baseline gate; any other fetch failure still refuses with the 500 naming
  the git output (kept as captured aside from exact-value scrubbing of any
  injected forge credential; credentialed URLs are refused up front by
  `gitnet.RefuseCredentialedURLs`). The same refresh runs before a plain Go at a
  `baseline_unparsed` provisioning stop; there a moved base is recorded and
  the run dispatches to provisioning, which judges the baseline at the new
  head, rather than clearing to active.

Both WIP cleanups refuse while the REQS file has uncommitted changes
(`refuseDirtyReqs`). Every REQS writer commits its own edit under the REQS
lock, so such a change belongs to someone else, and a cleanup committing the
whole file would put it in its owner's commit.

The REQS checkout is shared, and one push sends every local commit origin
lacks, whoever made it. Such a push runs under the binding of the writer
whose write does the push: earlier unpublished commits go along under that
binding and keep their own author and committer. No writer's commit contains
another person's change: each commits only its own edit to REQS. REQS
publishing never waits on another person's sign-in: a commit kept unpublished
by one owner's refused binding is published by the next writer whose binding
is usable.

A credential failure never runs git and is never reported as git output or as
a fetch, push or rebase verdict. Every consumer returns it as
`GitResult.CredentialFailure`. An `*InfrastructureError` is first retried
within the invocation, before git runs, under the backoff pushes and forge
writes share (`retryWithBackoff`), so a single-attempt activity such as the
merge gate or the commit stage is retried too; one that persists, or a
cancellation, leaves the activity as a plain error that its `RetryPolicy`
retries. A
`*Refusal`, or a remote the credential cannot be sent to, leaves as a
non-retryable application error (`GitCredentialRefused`) whose cause is the
original error, so `errors.As` still reaches the `*Refusal` inside the
activity, and whose details carry the sign-in Diagnostic. The archive passes
that error through unchanged, in place of its own `archive_failed`
classification, and the implement stage and final review return it ahead of
the verdicts they make of other errors (`mergeflow.IsCredentialFailure`).

Forge calls in the merge and PR flows follow the same rule
(`mergeflow.ForgeCredentialFailure`), asked before any forge-status handling.
The forge they resolve re-runs, under the same backoff, a resolution, a read,
or a write whose token failed before it was sent (`forge.CredentialUnsent`)
after an `*InfrastructureError`, so the single-attempt merge activities
recover too; one that persists leaves as itself. In the approved PR merge each
retry narrates on `stage_changed` and re-records `pr_merge`, as the merge's
own steps do, so the housekeeping sweep does not reap a recovering merge. A write that was sent and
then met a credential failure -- a PR create whose description continuation
could not be authenticated -- leaves as the non-retryable
`GitCredentialRefused` error, its details naming the text the opened PR is
missing, so no retry adopts it incomplete. A credential failure in a step after
the merge landed (the final-review comment, the note and close after a local
merge) stops that step's forge calls and records its failed
`operation_result` with the credential's own title, explanation and sign-in
help; the merge stands. One that stops the read confirming an accepted PR
merge records it as `pr_merge_commit_read`, and the merge returns to its PR
state unrecorded. A verification read stopped by one keeps its write's row as
unknown, with the credential's title and explanation in the detail, its help,
and the whole Diagnostic as `credential_failure`.

## State Model

Entity transitions validate the FSM and compare-and-swap the stored state;
a mismatched state rejects the write.

Workstream display state is a combination of:

- `stage`: the macro lifecycle state, currently stored as `status`.
- `runtime_status`: derived from execution records and workflow/agent liveness
  probes, including legacy runner process checks.
- `runner_stage`: the active substage inside a running stage.

The canonical user-facing state model lives in `WF.md`. Derived display fields
such as `runtime_status`, transitional status, and current errors are computed
server-side so CLI, TUI, bot, and future clients do not drift.
One function in `server/internal/api/story_status.go` (`deriveStoryStatus`,
then the waits in `storyStatusWaits`) answers a story's `runtime_status`,
`waiting_reason` and capacity wait, and the dashboard, the typed detail, the
list, the snapshot, the in-flight list and chat serve that answer. The waits it
reads, each off the record the wait already keeps: the runner's return (the
runner return hold), the merge's turn in the merge queue (the `acquire_lock`
substage, at `pr_open`, `pr_approved` or `merging`, "waiting for its turn to
merge") and, at `pr_open` without that stamp, its wait for the forge (the
standing merge-stop notice with verdict `await_forge`, "waiting for the
forge") -- both only while the merge workflow is open, reusing the merge answer
the read's collection already has, else probed under the read's runner-probe
batch or its activity memo -- and the runner slot queue. Last, a status still
idle after those reads `waiting` while its story holds the lane in planning
after a replan in any state but `approved` (`withStoryHold`, the rule of
`laneHoldingStory`), with the reason `story: <label>`, the story's status as
the shared `story_status` tone label names it. A single-row read takes the
story's status from one story read; the list, the dashboard and the in-flight
scan from one join per project (`ListOpenWorkstreamStoryStatuses`), never a
story read per row. That wait is display only: gates read the publish-free
status, and `withWorkInFlight` reads the idle under it. A merge whose liveness
cannot be read fails the read with a 503, as an unreadable runner queue does;
the dashboard instead reads that row `unknown` with its activity diagnostic.
After the waits the same answer decides the short label every read serves
(`servedTransitionalStatus`: alive by the server's clock, and served only while
the story is in no wait, else served empty with its expiry; `runtime_status`
is unchanged by it, and clients render it without judging an expiry), whether
work executes (`withExecuting`: a served label, or running with no hold
acknowledgement of the story standing, served as `show_activity` on the
dashboard rows, the typed detail and the snapshot) and
whether the next steps are withheld (`withWorkInFlight`: the snapshot's
`work_in_flight` and `steps_withheld`, which follow the status after the waits,
so work waiting for a slot over an idle story withholds them).

AI-resolve dispatch captures the preserved `merge_gate` origin or an unfinished
FIX publication in `ResolveInput`. The latter is identified by the next undone
FIX and its completed commit intent, even after the runner stage is cleared.
For either origin, `RunAIResolve` returns to `implementing`; `ResolveWorkflow`
uses `ResumeWorkstreamRun`, shared with AC amendments, to dispatch the ordinary
runner through `Server.ResumeWorkstream` and its lifecycle lock and FSM guards.
Before each dispatch, after a completed resolution or a scheduled FIX
(`continueRun`), the resolve runs `awaitHoldBoundary` at
`workflows.ResolveContinuationBoundary`, site `resolve-continuation-<n>`, each
its own `GetVersion` change: held, it is acknowledged like any boundary and
released by `ReleaseAcks` -- `StartupReleaseAfterReady` after a restart --
and the completed result stays in its
history, so nothing is resolved, recovered or rolled back again. Startup
recovery (`listInterruptedWorkstreams`) is not broadened for it: the
acknowledged resolve is the preserved hand-off. Only
`ContinuationHeldDiagnostic` -- admission's own pre-start refusal of a hold
that landed after the check -- returns the loop to the boundary, at the next
site; a site a history recorded before the boundary replays unversioned and
records that refusal as below.
A continuation that is not confirmed started -- the operator's cancel after the
resolve completed, a hold's refusal under a history from before the boundary,
or any other dispatch failure, whose start stays unconfirmed and which is never
redispatched -- is recorded on the
disconnected rollback context by `RecordResolveContinuationStop`: one
`resolve_continuation` operation_result on the workstream
(`RecordOperationResult` inside the write, published after commit) naming what
completed and was kept, the reason, the dispatch's Diagnostic in `related`, and
`hashd show` then `hashd run`, the unconfirmed record saying a run may already
be running. Deliberately its own operation, not `ai_resolve`, so a scheduled
FIX's handoff record keeps its slot; and not a run outcome, whose run and
execution authority (`checkRunExecution`, `recordedRunStart`) refuses an
outcome with no `run_started` row. The activity takes the source execution from
its runtime, records nothing when a run started since the workstream's last
move into `resolving`, and its row retires on a later `run_started`
(`workflows.ResolveContinuationRunKey`, the requirements-run retire signal). An
execution that scheduled the earlier run outcome replays it
(`resolve-continuation-record`).
The FIX's recorded rewrite lineage keeps its resolution out of the implementer;
normal verification and commit recovery finish the same plan entry.
PR presence only selects the destination for publish/merge-origin resolution.
AI resolve is a requested rewrite of the PR's branch
(`mergeflow.rewriteAllowed`): its admission (`resolveRewriteRefusal`) and its
push both ask `RewriteDecisionFor` with `requested` set, so a person's review
does not refuse it, while a failed or incomplete PR read, or a
`pr.completion` the forge cannot honour, does
(`mergeflow.resolve.rewrite_refused`), and the push keeps its publication
lease. It takes no acknowledgment input. Every automatic push site passes
`requested` false and stays review-protected, with its push-time recheck.
Every leg verifies the resolved tree before it pushes or records success: the
semantic leg from `merge_test_failed` runs the build at the tip
(`regenerateTip`, committing what the build rewrites) and then the merge gate's
commands, and the textual legs -- the simple-rebase fast path, the per-attempt
rebase and the post-agent resolution -- run the same tip regeneration and then,
in `blessBuild`, the merge gate's own command (`runPostRebaseTestSkipping`, required repair checks included; a build
that already passed on this tree is not re-run on either leg). `gateOptional` is `blessBuild`'s alone -- a textual leg is
publishing a resolved branch, so a gate with no command leaves it the logged
caveat plus any standing `RequiredChecks`, and it skips the verification
entirely when none stands. The semantic leg leaves it unset: dispatched over a
recorded gate failure, it reports an unconfigured gate as the failure, and the
unconfigured hard-fail itself stays with the merge, which is landing work.

A recorded command failure creates an obligation independent of repair retention.
A completed passing execution of that exact argv by hashd for the same workstream,
ordered after the corresponding failure, pays it once. A go-anyway acceptance
for exactly that execution's revision and failures also pays a test obligation
without rewriting its nonzero process outcome or failure evidence. Later rebases (including
document-only target advances) do not revive a paid obligation. Another recorded
failure renews only its command; replacing `current_failure` preserves other
unpaid commands and prior discharges. Configuration changes and skip flags do
not pay obligations. Manual `hashd test`, base comparisons, other workstreams,
narrowed checks and incomplete outcomes cannot pay them.

The server narrows execution reads by workstream and command before decoding evidence.
New failure anchors keep the server's durable execution-order floor; historical
anchors use their corresponding failed execution's insertion order, or the
original failure's server timestamp when available. `repair.created_at` never
dates a later `current_failure`, and runner clocks never establish this order.
When a historical failure has no execution anchor, the upgrade's execution-order
watermark conservatively admits later verifications; it does not preclude
provable passes before upgrade. No timestamp or pass is invented for historical records. Chute build and test
failures use their existing run evidence and retirement stamps even without a
repair row and never create or spend an automatic-FIX allowance. Re-entering
merge without a gate keeps each unpaid chute command; a qualifying pass stays
paid across restart, another attempt and later preparations in the merge lock.
Each preparation reads current obligations rather than retaining the attempt's
initial required-check snapshot. New chute records also carry the execution-order floor. Required
verification executes an unpaid command rather than borrowing an older content
cache pass. This changes command obligations only: retained evidence, ruling,
FIX binding, spent allowance and reset/checkpoint-reset/replan retirement
boundaries remain intact. Merge and FIX gates consume this same outstanding-command
projection. Each qualifying execution pays its command even if a later check
blocks the gate. Discharged commands add no execution beyond ordinary gate
policy. Reused verification retains its original workstream and execution order;
a configured-suite match or a full/fast pair alone cannot discharge a check.
Assigned context reads retain the raw repair separately for recovery ownership
and allowance decisions.

Explicit recovery and shared post-rebase verification retain each completed
command execution before the aggregate outcome, including when a later command,
regeneration commit, or publication fails. Each qualifying unrestricted pass
pays only its own command through the shared resolver; the retained repair
adds no replay after that discharge. Ordinary configured checks and cache
eligibility still apply. Reuse keeps its original execution reference and time,
and a touched-file fast pass never becomes an unrestricted command execution.
The successful-command list used to retire recovery clarifications is separate
from this evidence: an argv list alone cannot discharge an obligation.

Every failed verification exits through `parkVerification`, which repairs
nothing itself: no code-editing agent, no commit, no reset. It returns
`ctx.Err()` untouched on a cancelled context; otherwise it stores a failure
whose command RESOLVED as the durable evidence row (`storeGateFailure`; the
build's `BuildRun` is stored through `buildVerification`), records the
`ai_resolve` operation_result with `verification` (`established` when
`gateReturnedVerdict` holds, else `unjudged`), `verification_kind` and the
existing retries, and records an established failure as the workstream's
current merge-gate failure (`RecordMergeGateFailure` under
`MergeGateRecoveryKey`). With `ResolveParams.DeferRecovery` set, as
`ResolveAttempt` sets it, an established failure then returns
`AIResolutionRecoveryPending` with a `ResolveRecoveryPending` -- the failure's
identity (the command kept as captured; credentialed URLs are refused up front
by `gitnet.RefuseCredentialedURLs`), and the record's report and payload -- and
leaves the workstream at `resolving` with the tree at the tested revision.
`ResolveWorkflow` runs the `ResolveRecover` activity for it, under
`resolveRecoveryActivityChange` and a StartToClose of `resolveRecoverySeconds`,
once. `mergeflow.ResumeResolveRecovery` does nothing for a workstream no
longer at `resolving`, then `revalidateResolveRecovery` reads the command and
its complete output back from the merge-gate record
(`CurrentMergeGateFailure`) and parks on `revalidation` when that record's
current failure no longer matches, then admits the worktree against it
(`AdmitMergeGateRepair`, on `ws.Branch`, accounting working changes from the
`ResolveRecoveryPending.Baseline` the attempt captured as its first
verification leg began). A refusal parks on `admission` with the admission's
data through `parkVerifiedInPlace`, which skips `restoreResolveWorktree`.
Otherwise it calls `runflow.RecoverResolveVerificationFailure`, supplied by
`ResolveRecover` since mergeflow cannot import runflow, which reports each
step through `ResolveRecoveryInput.OnLeg` into the activity's heartbeat
details. It checks, in order, a FIX bound to the story's `merge_gate_repairs`
record and still undone (`mergeflow.BoundMergeGateFix`), a recovery question
already pending for the same command and tested revision, a consumed allowance,
a story with no problem or acceptance criteria, then `compareMergeGateBase` and
`adjudicateMergeGateFailure`. OBSOLETE and REGRESSION on a test failure and
FIXABLE on a build failure go to `runMergeGateFixGeneration` with the
`AdjudicatorRuling`, and `appendResolveMergeGateFix` appends the one FIX,
consuming the allowance and binding the command and `MergeGateRuling` in the
same CAS write, once the worktree is admitted again against the failure it
binds and `ResolveRecoveryInput.Baseline` (the `fix_generation_result` SUCCESS
row carries that admission's data under `bind_admission`); a refusal parks on
`admission` with `ResolveRecoveryPark.KeepWorktree`, so no restore runs.
`resolveRecords.handOff` first runs `admitHandoff`: `AdmitMergeGateRepair`
against the failure `BoundMergeGateFix` reads off the record (`failure_kind`,
`tested_sha`, `base_sha`), on the fresh workstream's branch, offering in order
the record's current failure when its revision or base differs, the
integration the latest `fix_handoff` record for that FIX names
(`resolveFixHandoffIntegration`, over `integration_sha` /
`integration_base_sha`), and the caller's own. `pushIfRemote` offers HEAD and
`RevParse(baseRef)` as `beginVerifying` read them when the leg's verification
began (`blessBuild`'s start, or the end of the semantic leg's `verifyTip`,
before its gate run), with the execution's baseline; `ResumeResolveRecovery`
and the rollback offer none of their own and account from the handed-over
`ResolveRecoveryPending.Baseline`. A refusal records a failed `ai_resolve`
row with `phase: fix_handoff_refused`, `fix_commit`, `worktree_kept` and the
admission's data under `admission`, and parks through `parkInPlace` with no
`restoreResolveWorktree`; `ResolveRecordedVerificationFailure` reads that
phase, so the rollback and the stale-resolving self-heal land it at
`merge_test_failed`, and `ResolveRecordedFixHandoff` never does. Otherwise
`handOff` records the non-success handoff (`phase:
fix_handoff`, `fix_commit`, the bound failure and the ruling, help `hashd
run`, under `established` this resolve's own failure when it differs, under
`admission` the admission's data, and `integration_sha` /
`integration_base_sha` when it was admitted through the caller's own integration),
restores a clean tree and transitions `resolving -> implementing` through
`resolve_resume_run` for every origin; the result is
`AIResolutionFixScheduled`, on which `ResolveWorkflow` runs no compensation
and starts one continuation through `ResumeWorkstreamRun` (`UnlessLive`, which
starts nothing over a run `WorkstreamRunLive` reports open). `pushIfRemote`
checks `PendingMergeGateFix` before anything publishes, so a retry that finds
the FIX bound and undone hands off to it without adjudicating. Every other
recovery outcome, stage failure included, returns a `ResolveRecoveryPark`
whose stage and failure the park's record carries under `recovery`; that park,
and an unjudged failure, restore a clean tree and park at `merge_test_failed`
through `resolve_test_failed`, with the branch at the resolved revision.
The park's record is written by `resolveRecords.recordRecoveryPark`, over the
payload the attempt handed across. A `ResolveRecover` that does not complete
returns its own failure as a non-retryable `resolve_recovery_failed`
ApplicationError carrying the step, or times out with that step as its last
heartbeat details, or is cancelled; the workflow's compensation passes the
failure and `resolveRecoveryLeg`'s step to `RollbackResolveRecovery`, which
writes the same park record with that step in place of the crash
operation_result and lands `merge_test_failed` by the recorded verification --
unless `PendingMergeGateFix` finds a FIX bound and undone that the recovery
stopped before recording a handoff to, which it records then
(`resolveRecords.handOff`, with the handed-over failure as this resolve's own),
landing `implementing`. That case skips the rollback's up-front
`restoreResolveWorktree`: the handoff's admission runs first, and only an
admitted handoff restores. Every rollback also skips it under a record written
since the workstream entered `resolving` that carries `worktree_kept`
(`resolveRecordedWorktreeKept`): a refused handoff, and a recovery park with
`ResolveRecoveryPark.KeepWorktree`, which `recordRecoveryPark` marks.
A non-repair test ruling with typed `fails_on_base` attribution instead parks
with `MergeGateBaseRedDiagnostic`, rendering the current failure's recorded
go-anyway refusals without re-evaluating eligibility. It opens no new question,
runs no FIX generation and consumes no allowance. `ResolveRecoveryPark.Diagnostic`
crosses `ResumeResolveRecovery` into `recordRecoveryPark` on the existing
`ai_resolve` operation record, with the established verification as related
context and any preservation instructions retained. This stop skips generic
park-help composition, which would offer another unchanged AI decision.
The operation's standing-record lifecycle and Diagnostic adapter remain the
same; action availability still comes from the existing guards. Bound-FIX
replay and same-failure pending questions take their earlier routes.
Other CANT_TELL parks open the repair-directed `merge_gate_recovery` clarification
(`recoveryClarification`), and its help leads with `hashd answer`
(`recoveryQuestionHelp`). While that question is pending the
`no_pending_recovery_question` guard (`fsm/guards_recovery.go`) refuses every
`add_commit` and `add_fix_commit` edge, and `no_run_past_recovery_question`
refuses every `all_commits_done` edge over a plan `fsm.PlanAllDone` reports
all done. The add-commit route refuses through `refuseForRecoveryQuestion`
before dispatching, and `PrepareAddCommit` asks again before its planner
runs and `FinishAddCommit` at the write. `AddCommitWorkflow` runs those two as server
activities around the planner call, which is the `plan_add` whole stage on the
story's runner, in its held checkout (an unplaced workstream is refused before
dispatch, pointing at `hashd story runner set`). The server renders the prompt
(`PrepareAddCommit`); the runner resolves the `plan_add` launch through the
stage port and runs the agent with the owner's credentials
(`runflow.RunPlanAddStage`); its outcome -- the reply, a failed call, or a
launch refused before any agent ran -- returns to the server, which writes the
plan or reports it. A prelaunch refusal fails the workflow carrying its
Diagnostic. Prepare and finish run once each, as the append is not
crash-idempotent; the planner call only reads, so its leg takes the agent
stages' infrastructure retries. The run route refuses the same way in any state when
`PlanAllDone` holds (`--run-anyway` included): the runner's select answers
all-complete on that plan and `runAllCompleteLeg` goes to the merge gate
without `clarification_check`, where `recoverMergeGateFailure` would rule on
the question's failure again. A run over undone work keeps its clarification
check, which stops on the blocking question. The guard reads ids alone
(`ListPendingClarificationIDsByWorkstreamKind`). Clients read the refused
rows: `buildWorkstreamNextSteps` drops them, the TUI footer and web verb bar
withhold `go` and `add` and offer the answer at the park, and the bot withholds
Run.
Answering at `merge_test_failed` maps to the existing `POST
/workstreams/{id}/answer`. Ahead of its runnable-state guard,
`registerWorkstreamAnswerRoute` asks `runflow.AdmitRecoveryAnswer` for the
pending recovery clarification; with one, `answerRecoveryClarification` refuses
a superseded failure, a bound FIX, a consumed allowance or a live answer
workflow with a 409 (`answer.recovery.*`). Before dispatch, `recoveryOptionRefusal`
also refuses a selected option without the supported `command: fix` intent,
including alternatives offered by older recovery questions. Number and label
picks (with a note allowed) use `reqs.PickCommandOption`; executability is never
inferred from wording. The 409 `answer.recovery.unsupported_option` Diagnostic
carries the complete selected alternative, the reason, and working advice:
`hashd run <ws> --run-anyway` only when its current availability offers it,
otherwise the standing records' next steps, or close when none are recorded.
Nothing is saved or dispatched, and the question, plan and allowance stay intact.
`recoveryClarification` offers code/test repair directions with explicit FIX
intent; the adjudicator's complete alternatives stay in `recovery.options`
and their labels and explanations are visible as nonselectable judge evidence
in the "Proposed question and choices" evidence appended to `context` by
`NewMergeGateRecoveryClarification`.
Free-text repair directions retain the asynchronous FIX path. An admitted
answer resolves an option pick once
(`PendingRecoveryClarification.ResolveAnswer`), and dispatches
`temporal.DispatchRecoveryAnswer` (`recovery-answer:{project}:{ws}:{clarification}`)
with the resolved answer and note and the complete raw submission, changing
nothing itself. Recording uses the same recovery option parser, so the saved
answer and bound ruling retain the selected repair direction and note.
`POST /clarifications/{id}/answer` on a recovery clarification (the bot's
Answer button) takes the same path under the same lifecycle lock
(`answerRecoveryClarificationByID`), and refuses a clarification that answer
would not go to (`clarification.recovery_question`) without saving it, so no
route records a recovery answer that no FIX follows.
`RecoveryAnswerWorkflow`'s `recovery_answer_fix` whole stage (one attempt; a
runner lost before it entered is recorded and dispatched once more) runs
`runflow.ScheduleRecoveryAnswerFix` on the story's runner, in its held checkout,
reading and writing only through the stage's port: a FIX whose binding's
`MergeGateRuling.Clarification` names this clarification (`answerFix`) and is
still undone skips generation; otherwise `runMergeGateFixGeneration` runs with the
`HumanRuling`, then `mergeflow.AdmitMergeGateRepair` admits the worktree against
`RecoveryAnswerAdmission.Failure` on `ws.Branch` with no verification baseline
-- a refusal is a `RecoveryAnswerStop` at `admission` with refusal
`RecoveryAnswerWorktreeNotAdmitted` and the admission's data, nothing written;
an admitted append's data is on its `fix_generation_result` SUCCESS row under
`bind_admission`, written before the hand-off, and rides
`RecoveryAnswerOutcome.BindAdmission` into `RecoveryAnswerRecord.BindAdmission`
and onto the succeeded row -- and the stage's fenced plan write (`answer_fix`,
`runflow.RecordAnsweredMergeGateFix`), given the `RecoveryAnswerFixWrite`,
admits `merge_test_failed` for that write alone, re-checking in the write's own
transaction the plan and clarification the stage read: in one
transaction it appends the FIX, `ClaimAndBindMergeGateRepair` consumes the
allowance with the current failure and the ruling, and
`reqs.AnswerRecoveryClarification` saves the answer through
the shared recovery option parser and guarded answer save, refusing
with `mergeGateFixRefusal` on a moved state, a changed plan, a clarification no
longer pending for the current failure, or a spent allowance; a refusal that
finds this answer's own FIX bound goes on to its hand-off. The hand-off is
`add_fix_commit` through `fsm.TransitionWorkstreamFrom` (`handOffBoundFix`),
skipped when already landed, after `mergeflow.AdmitBoundFixHandoff` -- the
admission every resolve handoff of a bound FIX asks, with no verification
baseline -- admits the worktree; a refusal is a `RecoveryAnswerStop` at
`admission` carrying the FIX and the admission's data, and an admitted
hand-off's data rides `RecoveryAnswerOutcome.Admission` into
`RecoveryAnswerRecord.Admission` and onto the succeeded row.
`RecoveryAnswerContinue` then starts the one run
through `Server.ResumeWorkstream` unless `Server.WorkstreamRunLive` reports the
run workflow open, and `RecoveryAnswerRecord` writes the `recovery_answer`
operation_result (`runflow.RecordRecoveryAnswerOutcome`) for every outcome but a
cancellation. A generated `Decline` carries `RecoveryAnswerNoCorrection` to the
recorder and writes the existing `declined` outcome: this answer was refused
because it directs no correction, so no FIX was scheduled. It retains the
complete ruling and decline reason, leaves the question pending and the plan,
binding and allowance unchanged, and never invites another answer. The
recording activity reads `Server.RecoveryAnswerDeclineHelp` at record time:
`run_anyway` advice is preferred only when current run availability, including
runner availability, offers it. Otherwise the current standing rows supply
their complete applicable help; answering again and withheld run, add-commit
or close commands are excluded. With no applicable standing help, add-commit
and close are offered only when the current action guards permit them, or
inspection when neither is available. A pending recovery question withholds
add-commit and both run variants over an all-done plan. Infrastructure failures
and other pre-append stops retain their existing recovery advice.
Once the answer's FIX is bound it writes a succeeded row first --
the `SucceededAt` sweep retires the CANT_TELL park's `ai_resolve` record -- and
any failed row after it carries the `fix_commit` key, so `FixCommitDone` retires
it. While the workflow is open, `recoveryAnswerAliveForWorkstream` folds its
fail-closed probe into the agent-work input of every `runtime_status` read: at
`merge_test_failed` and `active` it asks about the pending recovery questions and
the clarification an undone FIX's binding names, so the workstream reads
`running` until the run takes over. No Answer entry point offers a submission
while it reads so: the TUI footer and web verb bar read the publish-free runtime
status, the web clarification card reads it and a merge/resolve stage, and the
bot's show buttons, `/answer` list, question detail, `/answer CLQ-N` and
workstream answer read `runtime_status` or a merge/resolve stage, offering no
answer when the workstream cannot be read. The questions stay readable: the
bot's list and `/answer <workstream>` open them read-only as View. A hand-off that did not land is taken up by
the run itself: `runflow.SelectNextMicrocommit` runs `handOffBoundFix` for any
FIX bound and undone at `merge_test_failed`, so the run `hashd run` starts
continues to `implementing` and its `mc_selected` row names the admission. An
admission refusal is a `diagnostic.Error` carrying the admission's data, which
`RunnerSelect` returns as a non-retryable `select_outcome` ApplicationError
with `failureDetailsFromDiagnostic`, so the `run_failed` record carries it
whole and the workstream stays at `merge_test_failed`. Select fires `start_impl`
every time it hands out a micro-commit, after any bound-FIX hand-off. The
contract allows it from `active` and `awaiting_human_review` into `implementing`
(with its `state_changed`) and from `implementing` as an internal self-row that
records nothing; from any other state the table refuses it, and the run fails at
select with a `select_outcome` refusal naming the state, recording no
`mc_selected` row and starting no implementer.
`operationResultRetireSignals.FixCommitDone` retires a record naming a
`fix_commit` once the plan marks that FIX done, and `RecoveryQuestionClosed`
retires a park naming the recovery question it left pending
(`mergeflow.ResolveRecordQuestion`), and a `recovery_answer` row offering to
answer it again (`pending_clarification`,
`runflow.RecoveryAnswerRecordQuestion`), once that question is no longer
pending --
the reset, close or bound FIX that supersedes it writes no `ai_resolve` row. A failed tip regeneration first drops its own
uncommitted edits and introduced untracked files. The unconfigured and
unparseable-gate refusals store no row, because there is no command, exit code
or output to store and a row carrying only hashd's configure-the-gate help
would become the latest post-rebase failure `LoadPostRebaseTestRequirement`
reads. `RollbackResolve` and the stale-resolving snapshot
self-heal (`maybeHealStaleResolving`) land a workstream left at `resolving` at
`implementing` when `ResolveRecordedFixHandoff` finds a handoff record written
since its latest entry to `resolving`, and at `merge_test_failed` when
`ResolveRecordedVerificationFailure` finds that record; the self-heal sends a
workstream holding a bound, undone FIX with no such record to `merge_conflicts`,
never to `ready_to_merge` or `pr_open`. A push that then fails is
a publication failure, not a verification failure or a conflict:
`pushIfRemote` returns `ctx.Err()` untouched on a cancelled context, otherwise
reads the push through `classifyPushFailure` (`push_failure.go`, shared with
`pr push` and `pr create`) -- `killed`, `refused` (hashd's own refusal),
`rejected` (the remote refused the lease or ref), `transport` (git exited 128
on its own authentication or transport fatal line; a hook's output never
decides it) or `unidentified` -- and records the `ai_resolve`
operation_result with a kind-specific title, `phase: publication`,
`push_failure`, the `revision` the push tried to publish, a statement that the
resolution completed and its commits are kept locally unpublished, the push's
both-stream last-32KB capture as `output_tail` and the existing retry (a lease
rejection adds the publish verbs' look-first advice, and `--sync` when a PR
exists), with a `publication_failed` transcript entry, before anything else
runs. It resets nothing. An `unidentified` push with something to
verify (`verifiesNothing` false) then re-runs that verification once on the
revision (`runPostRebaseTestSkipping`, gate optional; the push's output is
never read for a verdict or a command), first stashing the worktree's
uncommitted changes: a failure, with or without a verdict, parks through
`parkVerification` with the rejection's record carried under
`push_rejection`, and a pass -- or a worktree not at the revision or not clean
after the stash -- writes the publication record again with
`push_verification` (`not_reproduced` with the `VerifiedCommands` that passed,
`gate_command_ran` and `tested_sha`, or `not_run` with its reason). A
`not_reproduced` pass whose gate command ran, with `refs/heads/<branch>` and
`HEAD` still at `tested_sha` and a clean tree, retries the same leased,
behind-base-guarded push once, pinned to `tested_sha` (`forcePushWorkstream`,
`<tested_sha>:refs/heads/<branch>`); `push_retry` records it -- `attempted` with
its `revision` before the push, then `published` (a succeeded `ai_resolve`
row, after which `ResolveRecordedPublicationFailure` no longer stands and the
leg continues as after a first push that landed) or `failed` (the standing
publication record). A landed retry whose `published` row cannot be written
returns an error saying the push landed, with `attempted` standing. A retry
not taken carries only the `reason` naming the failed condition. The budget is
one per entry to `resolving`: `ResolveRecordedPublicationRetry` over
`resolveEventsSinceEntry` -- the latest retry's outcome and revision -- read
before any push, so a re-execution that finds a retry recorded pushes and
verifies nothing: a `published` retry of the revision the branch still holds
continues as a landed push, and any other records a `refused` publication
failure. The publication failure leaves `resolving` by
`ResolvePublicationFailureExit` off a fresh workstream read: a `ResumeRun`
origin to `implementing` through `resolve_resume_run` with the `merge_gate`
substage kept (help `hashd pr push` when a PR exists, then `hashd run`), else
`pr_open` through `resolve_success` (`hashd pr push`) or `ready_to_merge`
through `resolve_success_no_pr` (`hashd merge`). A record write that fails
takes no exit: `RunAIResolve` returns `ErrPublicationUnrecorded` carrying the
failure's report, `ResolveAttempt` types it as a non-retryable
`resolve_publication_unrecorded` ApplicationError, and the crash leg passes
`PublicationFailed` so `RollbackResolve` takes the same exit. Its
`AIResolutionPublicationFailed` outcome keeps `ResolveWorkflow` from reporting
a resolution or starting `ResumeWorkstreamRun`, and `RollbackResolve` and
`maybeHealStaleResolving` land a workstream left at `resolving` over that record
(`ResolveRecordedPublicationFailure`) at the same exit; the crash leg writes
its system_error but no crash operation_result over a standing publication
record.

A resolved landing has one server-owned `resolved_landings` row. Immutable
facts bind its project, workstream, repository, branch, execution, runner and
placement, original tip/WIP, resolved tip/base, original remote lease,
publication obligation, return state, resolver origin, continuation parent and,
for a story rebase, every generated file it resolved with the base's copy (the
land step is handed that list from the result of the step that completed the
rebase, which reports every file its replay took across continues, kept in the
rebase's `taken` record; a take recorded before it was made counts only if its
stop's resolution is the base's copy, and a stop continued outside hashd before
the take was recorded is refused as an unknown replay rather than guessed; the
server checks each is a path in the repository).
Git refs retain objects and record atomic local moves; they do not certify
publication. Events project the row for operators, never infer its state or count.

Before publishing, the assigned stage records `resolved`, then `publishing`.
Exact origin confirmation records `published`; an actual `BehindBase` verdict
records `refused_base_moved` only for resolved work. A proven no-send/refusal is
`not_published`; a lost outcome is `unconfirmed`. A later no-send retry cannot
cancel evidence of an earlier possible write. Recovery never pushes. It may
confirm the exact published tip, finish a known landing, or restore a proven
unpublished attempt and record `undone`. Equality with the old remote lease is
not proof that no push happened. Exact parity satisfies publication without
claiming a remote code change. The ordinary push retry policies are unchanged.

Local application is acknowledged through the record. Acceptance commits the
base, existing return transition, ordinal and standing operation result together.
A story rebase's succeeded result also carries the landing's facts, read from
its record, as one typed payload (`mergeflow.StoryRebaseLanding`, key
`rebase_landing`): the base it landed onto, whether the push moved origin's
branch, whether uncommitted work was carried, every generated file kept from
the base, and how many base-moved continuations preceded it (its parent's
ordinal). That row (`mergeflow.StoryRebaseLandingRecord`) is classed
`invalidated_by: code_change` and stands as the landing's notice
(**Standing-record evidence and rendering**, story-rebase outcomes).
Active recovery refs are forgotten only after acceptance; identified retained
refs preserve the resolved objects. An AI resolve returns to `implementing` for
a runner origin, otherwise `pr_open` or `ready_to_merge`. A resolved story rebase
whose base moved keeps its rebased branch and carried work rather than undoing it.

A refused landing fixes one successor before dispatch. Runner-origin resolves
continue through the ordinary run admission; PR/ready resolves and story rebases
continue through the ordinary rebase admission. Story-rebase continuations use
ContinueAsNew, with AI conflict handling only when the prior origin was AI;
manual origins still wait for a person. No gate, lease or final-review guard is
bypassed. Exact Temporal identity and the landing memo reconcile lost start
responses; an unrelated live workflow does not count as a started continuation.

The accepted parent/child series permits ten automatic continuations. The
eleventh refusal keeps the resolved work and stops with its revision and the
existing `hashd run` or `hashd rebase <story> -y` command. Duplicate acceptance
cannot increment or reset this ordinal. Operator dispatch starts a new series;
confirmed publication fulfills the outstanding obligation. A rebase retains a
first-publication obligation across cancellation and an explicit retry. An
unconfirmed handoff or a successor that ends without landing records a durable
stop naming the retained revision, `hashd show`, and the continuation command.
A snapshot cannot settle a pending landing from a clean checkout.

The transport is internal: typed `resolved_landing` on existing stage-context,
and a typed change/receipt on existing stage-run-evidence, one operation per
call under `StageWrite`. Assignment and workflow facts supply authority; the
runner supplies Git evidence only. There is no new URL, user-facing REST field,
CLI, setting, FSM state/trigger or timer. Server and runners upgrade together;
there is no compatibility shim for the old publication flags.

The semantic leg retires the break its passing gate suite answered
before it pushes, as the textual legs do. A later succeeded
operation_result -- `pr push`, a merge, a resolve -- retires the record through
the existing success sweep. A pass of the gate's own command calls
`SupersedePostRebaseTestFailures`, as every other verified-pass site does, so
`LoadPostRebaseTestRequirement` cannot hand the
next implementer a command just proved green. `PreValidateResult.TestsSkipped`
is what decides that, and it answers only "did the gate's own test command
run": `runPostRebaseTestSkipping` carries the policy's answer through the
`RequiredChecks` results, so neither leg reads a passing repair check as the
branch's suite and retires a recorded break on it.

**Answer paths that run a command.** Two clarification kinds take an answer
that runs something rather than one that is only saved, and both answer
routes reach each: `registerWorkstreamAnswerRoute` and
`registerClarificationAnswerRoute` route by kind, the by-id route under the
same project lifecycle lock, admission and owner guard, so no route saves
either answer without what it runs. The merge gate's `merge_gate_recovery`
answer, above, dispatches `RecoveryAnswerWorkflow`, which saves the answer
only with the FIX it schedules. The implement loop's `judge_cant_tell` answer
(`api/judge_answer.go`) runs an operator command instead. New parsed judge
suggestions are stored as numbered choices whose command is always `run`,
carrying the choice and note as guidance. Fallback and historical lists keep
their stored commands; legacy judge suggestions remain unnumbered context.
Full gate logs stay in their evidence records and are referenced from new
questions and historical prompt rendering. A full reset retires pending
questions about the discarded test/build attempt, not unrelated questions or
answered rulings.

At answer time: right after the owner
guard, ahead of the blank-answer check, the recovery dispatch and the
runnable-state guard, the workstream route lists the pending clarifications
and hands a set holding this kind to `answerJudgeCantTell`, so a set holding
it beside a recovery question is refused as mixed; `POST
/clarifications/{id}/answer` hands it there through `answerJudgeCantTellByID`,
skipping its generic blank refusal. A blank answer gets the no-pick refusal. A set with any other pending clarification
is refused (`answer.judge_cant_tell.mixed`), and so is an answer
`reqs.PickCommandOption` finds no option in (`answer.judge_cant_tell.no_pick`,
help listing each `N. label`), both with nothing saved. The picked option's
`command` field selects the command's own server body: `runWorkstreamLocked`
with a `workflows.RunClarificationAnswer` that the run's first cycle saves
after its claim (`RunnerSaveClarificationAnswer`), and that is not saved when
the run route instead resumes a held run, which the response says;
`replanWorkstreamLocked` with the note as its feedback, then
`reqs.SaveResolvedClarificationAnswer`; or `closeWorkstreamLocked` with default
flags and a `closeTxHook` that saves the answer in the close's transition
transaction and publishes the flip after commit. A refused command returns its
own Diagnostic and leaves the question pending. Every other kind keeps
`reqs.ResolveOptionAnswerMatched`'s whole-answer index match.

**Verdict-gate records have no answer path.** The kinds `plan_defect`,
`ac_conflict`, `ruling_defect` and `ruling_conflict` (`reqs.VerdictGateKinds`)
record a review judge's verdict naming the level of the authority hierarchy
it found wrong: a micro-commit's description, an acceptance criterion, a
prior operator ruling, or two rulings against each other. Each is
workstream-scoped and always non-blocking (`ValidateClarificationDrafts`), so
it trips no pending-clarification guard and the run `hashd approve` starts
does not park again at its clarification check. No answer resolves one: the
workstream route, the by-id route and both answer availability reads refuse
any answer while one is pending (`verdictGateAnswerRefusal`,
`answer.verdict_gate`), naming the gate's own verbs, `hashd approve` and
`hashd reject`. None enters the acceptance-criteria amendment path, which
stays `requirements_conflict` / `ac_edit_proposal` only.

### Current activity readers

This is the existing implementation inventory.
[WF.md: FSM activity authority](../WF.md#fsm-activity-authority) describes the
shipped state and execution-ownership boundaries. The readers below use
different liveness and outcome rules; no shared activity-result implementation
is claimed here.

**The forge's reviewer, dated against head**: hashd's own reviewer is re-run every cycle, so its `request_changes` is always an answer about the commit at head — it cannot be stale, and it drives `changes_required` on its own. A forge's aggregate CHANGES_REQUESTED is not: it is a derived state built from a past review event that no forge recomputes when new commits land, so on its own it drives nothing. What drives the status is the freshness test the merge stop already ran (`mergeflow.ClassifyChangesRequested`, recorded on that stop's row and handed back to the derivation as `fsm.ForgeChangesRequestedFreshness` by the workstream reads). **At-head** — a reviewer requested changes on the commit the PR points at now — reads exactly like the internal verdict: `changes_required`, alongside the current error the merge stop's own fault record already carries, titled "Changes requested by &lt;reviewer&gt; on &lt;head&gt;" -- or worded as unpublished local work when the branch holds commits the PR has never been shown ([WF: The local branch against the published head](../WF.md#the-head-test-on-a-forge-changes-requested-verdict)). The derivation drives the status only: the record is the one error row, so `hashd show` prints the sentence once and the dashboard badge counts one problem once. **Stale** (every changes-requested review predates the head) and **undecidable** (the review read failed, no head to compare against, or a backend that cannot attach a commit to a review — always GitLab and Bitbucket, and Gitea whenever the read drops `commit_id`) drive neither status nor error: the aggregate decision field is the thing the test exists to distrust, and undecidable is the case where it is all we have, so the stop stays a notice — visible, never red. The derived state needs no clearing rule of its own: the record it is read off classes itself `invalidated_by: code_change`, and when that retire drops the record the status goes with it. The retire fires on a *declared* code change, and only the publishers that record an outcome row of their own declare one — the two `pr_*` verbs, `ai_resolve`, and the runner's fix push to an open PR, which records under `pr_push` for exactly this reason: it is the run this record's own help prescribes, so it has to be able to drop the verdict it addressed (in every autonomy mode; a run that publishes a branch its open PR does not carry runs the `pr push` verb's own `RunPRPush` and declares on that verb's row).

**Publish liveness**: `pr create` and `pr push` dispatch as their own workflows (`prcreate:{project}:{ws}` / `prpush:{project}:{ws}`) but never move the workstream into a stage of their own — a push runs while the workstream sits at `pr_open`. No macro stage carries their liveness, so the API read helpers probe the workflow ID directly and feed the answer to the derivation, where it outranks the review verdict: a push executing over a `request_changes` review reads `running`, not `changes_required`. It outranks nothing above that. The run-derived `failed`/`blocked` verdict and a blocking clarification are both decided first, so a genuine run failure or blocked verdict still beats a live push (pinned by the `open_publish_does_not_mask_failed_run` case). The probe therefore changes the answer only where the workstream has no failed/blocked last run and no blocking clarification; `merge_test_failed` and a post-FIX `awaiting_human_review` are reached precisely *with* such a run, so the breadth below buys nothing there. That is the intended trade — reporting `running` over a real failure would hide the thing the operator has to act on — and its cost is that those stages still pay for a probe whose answer is discarded. Which probe fires is each dispatch endpoint's own precondition, so the read cannot be blinder than the operation it reports — a workstream with a `pr_number` is probed for a push **in any stage** (push imposes no stage gate, and a PR survives `pr_changes_requested` back to `active`, the merge-track parks, and a FIX run's `awaiting_human_review`), and one without is probed for a create only from `create_pr`'s sources (`ready_to_merge`, `final_review_with_concerns`), which a create cannot outlive because the endpoint refuses to dispatch once a PR exists. The two are mutually exclusive: at most one workflow ID asked about per workstream, none at all for a workstream that can neither push nor create, and none for a row whose answer the derivation would discard anyway (a terminal stage, or set runner fields — both decided by earlier branches). That last skip belongs to the derivation only. Availability has no later branch to discard the answer — the probe alone decides whether the verb is offered — so the `pr_push` row asks about the push workflow unconditionally, and a live push at `implementing` (a plain push is not runner-gated) or at a terminal stage still withholds the verb. A per-request memo makes the repeat question free: the detail read asks once for the status and once for the affordance, and pays one RPC. Unlike the active-operation probe this one fails **closed**, on a sub-second bound. There the macro stage is independent evidence that work is underway and the probe only asks whether it is still alive; here the probe is the only evidence, so answering alive on a visibility error would paint every PR-stage workstream as running. For the same reason the signal never yields `interrupted`: nothing records that a publish was dispatched, so a workflow absent because it died is indistinguishable from one that was never started.

The same memoized probe decides the live-retry fold for standing operation faults (WF.md, **Stopped-operation records**). That reader acts on the answer, so it does not take the derivation's skip: `operationLiveRetry` (workstream) and `storyOperationLiveRetry` (story) ask about the deterministic singleton of the row's own operation, only while such a fault survives the retires, on the read's own batch budget and memo. What counts as started again is an open execution of that singleton that started strictly after the row's `created_at`. Such a row is folded: `OperationResultSurfacesFromLatestRows` serves it on the notice surface (`current_notices`) with `retried_at` (`fsm.CurrentError.RetriedAt`) and hands the derivation no changes-requested verdict from it, so it is counted nowhere a current error is -- error counts, red runtime status, the stop line, alert tier. An operation the builders do not map is never folded. The run case needs no probe: while a live runner claim names a run, `ComputeCurrentErrorsForWorkstream` serves the newest run that is not the claimed one, when failed or blocked, folded under the claimed run's start (`fsm.RetriedRunFailures`; the start is the claimed row's `started_at`, else `GetRunStartedAt`), and only when that start is strictly after the failed run ended. `fsm.ComputeCurrentErrors` still returns nothing on `running`; a retained run failure under a recovering operation (`LiveOperationOverRetainedRun`) holds no claim and stays an error.

**A publish is not agent work.** Broadening `running` reaches every consumer that reads it as "an agent is working on this", which is wider than the publish verb, so the derivation ships two values and each consumer picks one:

- `runtime_status` — publish-inclusive. Read it for **"is something happening"**: a spinner, a busy glyph, the `<stage> / <runtime_status> (<runner_stage>)` display line. A live publish reading `running` there is the point of the feature.
- `runtime_status_excluding_publish` — the same derivation with the publish input forced off (`fsm.RuntimeStatusExcludingPublish`, and the field of that name on the snapshot, the workstream detail/list rows and the dashboard rows). Read it for **anything that hides an operator verb, suppresses `current_errors`, or reports loop position**. Those answer "is an agent working / what must the operator act on", and a publish changes neither: it produces no verdict, so it cannot stale a review, and it puts no loop in flight.

Both come from one derivation, so they agree except while a publish workflow is open. A client that does not get the second field falls back to the first — a server without publish liveness never reports `running` for a publish, so the two are identical there.

Where each consumer landed:

| Site | Reads | Why |
|---|---|---|
| `fsm/current_errors.go` suppress branch | publish-free | Emptying the error surface on `running` is right for a runner producing the next verdict, wrong for a publish producing none |
| `api/current_errors.go` (detail + list/dashboard paths) | publish-free | Same; feeds `hashd show`, the TUI error panel and the dashboard `[!N]` marker, and the error half of each workstream read's `attention_count`, to which `unresolvedPRThreads` (`api/pr_readiness.go`) adds the current PR's unresolved review threads from its `pr_watch` snapshot ([The attention total](../WF.md#stopped-operation-records)). The same file also computes `current_notices` -- see [Stopped-operation records](../WF.md#stopped-operation-records) |
| `api/snapshot.go` `LoopExit` / `LoopProgress` gates | publish-free | A push does not put a loop in flight; the publish-inclusive value made the panel claim a live attempt whenever someone pressed push |
| web `RunnerBusy` | publish-free | Hides the whole merge/pr/push/close bar **and** the approve/reject/reset card — a push took approve/reject off the page, with no reason shown, for the minutes a pre-push hook ran |
| web `canReset` | publish-free | Reset is an operator verb |
| TUI `detail.py` G-key resume-guidance prompt | publish-free | A push masked `changes_required`, so G dispatched without offering the guidance prompt that verdict exists to trigger |
| web status line, TUI `detail.py` sub-title | publish-inclusive | The `<stage> / <runtime_status>` display line, not a gate. No runner stage is stamped during a publish, so it reads e.g. `pr_open / running` |
| TUI dashboard spinner | publish-inclusive | A busy glyph answers "is something happening", which a publish is. It hides nothing |
| web `storyCaps` inputs (`http_service_stories.go`) → `CanAnswer`, `CanClose` | publish-free | A `pr push` on the story's workstream disabled Answer/Close on an implementing story -- false; nothing was running, a branch was being pushed. The panel's one display use (`WorkstreamRuntime`) takes the same value. `CanRun` and `RunDisabledReason` no longer read the runtime: they come from the workstream's `run` row ([Go's availability row](#gos-availability-row)) |
| web `workstreamQueueRow` (dashboard list) | publish-free | Needs you placement is "what the operator must act on", and it is the one value that partitions Needs you from In progress. A push dropped a `changes_required` workstream out of its review slot and, read publish-inclusive, would have moved it to In progress. A live publish is reported on the workstream's own page (`pr_open / running`), not on the dashboard |
| web Workstreams list pill + bucket (`WorkstreamItemView.Gate` → `displayStatus`, `view.WorkstreamBucket`) | publish-free | The pill and the Live / Broken / Needs you / ... bucket are "what must the operator act on"; a push over `changes_required` must not lift the row out of Needs you or change its pill for the minutes the hook runs |
| web Workstreams list sub-line (`workstreamStageLine`) | publish-inclusive | The `<stage> / <runtime_status> (<runner_stage>)` display line, same as the detail status line; a live publish reads `running` there on purpose |
| TUI `story_detail.py` Workstream line (stage · runtime) | publish-free | A display of the linked workstream beside the story's own status. G and its refusal no longer read the runtime: they come from the workstream's `run` row ([Go's availability row](#gos-availability-row)) |
| TUI `display_models.is_story_locked` | publish-free | Labelled the story `[LOCKED]` for the minutes a pre-push hook ran |
| TUI `detail.py` `_resume_stop_reason` | publish-free | Renders the text for the prompt whose gate is publish-free; the two must read the same value or the modal explains the stop with the word "running" |
| `hashd` CLI status line (`cli/list.go` `workstreamStatusDisplay`, reached from `hashd list`, `hashd show` and the `status_display` field of both `--json` forms) | publish-inclusive | The `<stage> / <runtime_status>` display line, same as the web's. The CLI's one gate on the field is `hashd show`'s `inlineBlockedReason` (`cli/show.go`), which keys on `blocked` -- a value publish liveness never produces -- so the broadened `running` reaches nothing that withholds anything |
| Telegram bot `_derive_status_label` (`telegram_views.py`) | publish-inclusive | A status label, not a gate. It reads the field only in its `blocked`/`failed` branch, so the publish input cannot reach the label; the bot's own `running` comes from the runner's `is_running`, not from this field. The `/status`, `/list` and `/show` renderers print a served `paused` with its readiness over that label (`_status_text`), leaving the label the action buttons gate on unchanged |

`ComputeRuntimeStatus` itself, the `RuntimeStatus*` constants and `RuntimeStatusValues` are the derivation and its vocabulary, not consumers — a publish-derived `running` is produced there deliberately. The `interrupted` check in the web review section is unaffected: publish liveness never yields `interrupted`.


**Not consumers of `runtime_status`** — they compare the literal string `"running"` against a different state machine, and no publish input reaches them: `web/internal/service/http_service_plan.go` and `hashd_tui/watch/plan.py` (×5) read the **discovery / plan-run** status; `hashd_tui/watch/detail_display.py` reads a **per-stage record's** `status` inside a run. Listed so this table reads as the closed inventory it is, rather than costing the next reader the same re-derivation.

The same probe backs the affordance, not only the status — and the two halves are at different stages of delivery. **Create is enforced end-to-end**: the `no_active_work` guard (`server/internal/fsm/guards_activity.go`) asks about the create wherever one can run and sits on the operator's `create_pr` edge from `ready_to_merge`, `requirePRCreateAvailable` 409s on it, and the TUI withholds P while the row is blocked, so a second `pr create` is not offered and does not reach the Temporal singleton. The reason does not ride the footer -- that is a key legend, not a status line -- it rides `hashd show`, whose next-steps block prints the blocked action with its failed guard's reason (`printActionSuggestion` over `firstGuardFailureReason`, `cli/show.go`). **Push is enforced server-side and read by the two panel clients**: the `pr_push` capability row (`server/internal/api/workstream_availability.go`) reads `available: false` with the reason while a push runs, and `requirePRPushAvailable` (`server/internal/api/mutations_pr.go`) 409s on that row, so a blind second press is refused with the reason rather than reaching the Temporal singleton — which stays the backstop for the race the row cannot see, a push whose start visibility has not caught up with. The row is also unavailable while a merge workflow is open for the workstream, with `no_active_work`'s merge reason (`fsm.ActiveMergeReason`), so a plain or `--sync` push cannot be dispatched over a running PR-mode merge. The endpoint passes the workstream's status at dispatch to the push workflow as `expected_status`, and the push's terminal transition is source-checked against it; a workstream that moved during the push is left where it is and the push records a failed outcome instead. The TUI's P key takes its presence and its press from that row once a PR exists -- a blocked row withholds the key, the same as a verb that does not apply (`_server_gated_binding("P", "push", "create_pr", CAPABILITY_PR_PUSH)` in `watch/detail.py`, with merge mode still deciding whether PR is the route); the web reads `wsGateAction(vm, "pr_push")` and disables the `hashd pr push` button on it (`web/internal/web/page_workstream_detail.templ`). The CLI is the one surface that does not: `actionSuggestion` (`cli/show.go`) has no `pr_push` case, so `hashd show` drops the row entirely and a push during a push still collects the 409 on press. Adding that case is the follow-up. Server binds the guard's publish sources (`fsm.PushActivity`, `fsm.CreateActivity` in the activity providers) and the read helper to one memoized probe, so what the row reports and what the derived status says cannot disagree; the guard keeps the probe's lookup failure (`publishExecution.Err`) where the derived status reads it as not open.

### Gate aging thresholds

The `gate_aging` setting holds the thresholds at which the age of an item
waiting at a human gate reads amber, then red: `gate_aging.amber` (default
`3d`) and `gate_aging.red` (default `7d`). It is system-only: one set of
thresholds applies server-wide, and a project-scope write is refused. Each
value is a positive duration in the canonical grammar (`server/internal/duration`)
and is stored in its canonical form. A write or reset that would leave red not
later than amber is refused with a `config.gate_aging` Diagnostic; the check
runs inside the system config's locked update, on the layer as the change
would leave it, so a refusal stores nothing. `config.LoadGateAgingAt` reads
defaults plus the system layer on every call, so a changed setting applies on
the next read.

### Served gate age

Story detail (`GET /stories/{id}`), workstream detail (`GET /workstreams/{id}`),
its snapshot (`GET /workstreams/{id}/snapshot`) and the story and workstream
rows of `GET /dashboard` carry `gate_age_seconds` and `gate_aging_level`
(`types.GateAge`, embedded in each). A story and its workstream are one
identity, so they serve one fact: the age of their longest-waiting open gate
occurrence, the earliest open `started_at_ns` under the story across the gates
of both (`gate_occurrences`, WF.md **Gate age**). The age is wall-clock time
from that start to the read, floored to whole seconds; the level, of the
unfloored age against thresholds kept at their written precision, is `none`
below `gate_aging.amber`, `amber` from it and `red` from `gate_aging.red`
(`gateage.Level`). An item with no open occurrence reads `none` with no age.
Each read takes the thresholds once (`Server.readGateAgeClock`) and asks no
workflow engine: a single-item read takes its story's earliest open start
(`EarliestOpenGateStart`), and the dashboard takes every served row's from the
open occurrences of the story identities it serves, whatever their status or
owner, read in bounded batches of story numbers
(`ListEarliestOpenGateStartsByStoryNumbers`). List endpoints
(`GET /workstreams`, `GET /stories`) do not carry it.
Surfaces tone the level through the `aging_level` domain of `tone.json`:
`amber` is `warning`, `red` is `danger`, and `none` has no entry, so it keeps
the unknown treatment.

The per-project housekeeping sweep records each crossing
(`Server.recordGateAgeCrossings`): for each open occurrence whose age has
reached a level not yet recorded on it (`gateage.Crossing`), one write marks
the level on the row (`amber_crossed_at_ns`, `red_crossed_at_ns`, a CAS that
records nothing for an occurrence closed or marked since the read) and records
a story-linked `gate_age_crossed` timeline event, published after commit;
recording never waits on alert delivery. The sweep, not the bus frame, then
writes the reminder of each recorded crossing later than the occurrence's
`reminder_written_at_ns`, oldest first (`Server.deliverGateAgeReminder`), and
moves that mark only after the alert write succeeds, so a restart or failed
write leaves it due for the next sweep. The alert write inserts a receipt
(`gate_age_reminder_receipts`, keyed by project, occurrence and crossing) in
the system database's own transaction and raises nothing when one exists;
the sweep drops it after the mark moves. A retry across the gap between the
two databases' commits therefore writes nothing again, and alert pruning
cannot remove the receipt. Once per occurrence and level; an
occurrence first seen past red records only red.
It reads the thresholds once per sweep and only open occurrences
(`ListOpenGateOccurrencesForCrossings`), never the events table.

After every occurrence's crossing and reminder, the sweep posts each crossing it recorded as a `gate_age_crossed` story
note (`Server.documentGateAgeCrossing`, through `documentStoryForOwner` and
`DocumentStoryMilestone`): triggered by each amber or red crossing the sweep
records, posted only to linked items of connectors that can write and declare
`CanCreateStory` (`canTakeGateAgeNote`; when the capabilities cannot be read,
nothing is posted, unlike the other kinds' attempt-all fallback), written with
the story owner's account (withheld and recorded for a story with none), and keyed by gate occurrence and level
(`gate-age-<occurrence>-<level>`), so the workflow ID refuses a repeat. It is
default-on and switchable through `outbound_notes`, and does not read anyone's
Slack or Telegram alert settings. Its failure never counts as a sweep error,
and a dispatch lost between the crossing's commit and the dispatch is logged
and not retried, like every other milestone note.

## Story identity

A story's identity is its project-scoped, immutable `stories.number`; its textual ID is a label. The story's current type supplies the displayed prefix through `storytype.IDPrefix` / `storytype.FormatID` (`server/internal/storytype/storytype.go`), so `STORY-0004` and `BUG-0004` in one project name the same story when its number is 4. The contract:

1. **Project-scoped lookup by number.** `stories.number` is stored on every row: `stories_number_bi` refuses an insert whose ID carries no number, or whose `number` differs from it, or which is at or below the project's `story_number_marks.high_water`; `stories_number_ai` stores the number and raises the mark in the inserting transaction; `stories_number_bu` refuses any update that changes it (`server/contracts/schema.sql`, the `stories` table and its triggers; `server/internal/db/migrations/000082_story_number_identity.up.sql` / `.down.sql`). `story_number()` is `storytype.ParseNumber` registered as an SQL function, and `refuseStoryNumberConflicts` refuses, before 000082 runs, a database whose IDs carry no number or share one (`server/internal/db/story_number.go`). The unique index `idx_stories_project_number` makes (project, number) a lookup key. `GetStoryByProjectNumber` and `ListStoriesByProjectNumbers` (`server/queries/stories.sql`) read stories by it over this index, for the story reference resolver.
2. **Cross-type uniqueness.** The unique index `idx_stories_project_number ON stories(project, number)` (`server/contracts/schema.sql`, created by 000082) enforces it: the index has no type column, so a `STORY-` and a `BUG-` row of one project cannot share a number. `story_number_marks` is per project across every type, so a deleted story's number is never reissued under any prefix.
3. **Relabelling by current type.** `FormatID(storyType, n)` is a pure function of the type and the number, so the current label is derivable from the row's `type` and `number` at read time. A retype (`UpdateStoryType`, `server/queries/stories.sql`) writes only `type` and leaves the stored `id` with the prefix it was minted under; `stories_number_bu` would admit a relabelled `id` carrying the same number. The label is `storytype.FormatID` over the row's current `type` and `number`, composed on read through the `notify` served-label path (`notify.StoryLabel`, `LinkedStory` and the direct `toast` story paths) and served as `story_label`; nothing stores it, and `attention_title` on history reads names the current label.

### Story reference resolver

- `storyref.Resolve(ctx, queries, project, ref, mode)` (`server/internal/storyref/storyref.go`) is the one server-side story reference resolver; it returns exactly one `db.Story`. `storyref.ResolveMany` resolves a list such as `depends_on` to its stories (`[]db.Story`) in input order, and fails as a whole on the first malformed, refused or missing reference; a writer builds the stored links from those stories with `storyref.LinksFor` (`server/internal/storyref/link.go`). The api adapters are `resolveStoryRef`, `resolveStoryRefs`, which returns the stored IDs, and `resolveStoryLinks`, which returns the stored IDs and their links (`server/internal/api/story_ref.go`).
- Accepted forms are `storytype.ParseRef`'s: a known prefix, one dash and digits (`STORY-0176`, `BUG-176`, `ARC-0176`), and, where the argument accepts only stories, a bare positive number (`176`, `0176`). Leading zeros never matter, and the prefix does not have to be the story's current one: every form of number 176 names the same story.
- Lookup is by (project, number) only, through `GetStoryByProjectNumber` / `ListStoriesByProjectNumbers`. The resolver never strips a prefix, never falls back to the exact textual ID, never picks a nearest match and never reads another project's rows.
- Story-only versus multi-kind: an argument built with `storyref.StoryOnly` takes a bare number; one built with `storyref.MultiKind(otherForms...)` refuses it, even when no other kind could match, with a Diagnostic whose help names the prefixed forms and the argument's other forms (such as `S-<id>`). This is CLQ-457's rule, with CLQ-466 settling that an argument naming a story or its workstream is story-only.
- Refusals are Diagnostics: a malformed reference is `story.ref_malformed` and a refused bare number `story.ref_bare_refused`, both made before any lookup and both a 400. A well-formed reference with no match is `story.not_found`, the existing story 404 (`projectStoryNotFoundError`, sharing `storyNotFoundError`'s body), whose did-you-mean is drawn from the request's project only and stays advisory help and data, never applied.
- A resolved request keys everything on the returned story's stored `id`: admission, FSM CAS, `reqs.WithStory` ownership, planning claims, Arc proposal operations, Temporal singleton IDs and the structured links it stores. Every server story entry point calls the resolver before any lookup, guard, lock or write, so the alias forms of one story share one admission identity.
- Workstream references: `storyref.ResolveWorkstream(ctx, queries, project, ref)` is the resolver's entry for an argument naming a workstream (CLQ-466: story-only, so a bare number is accepted). A story form resolves to the story by (project, number), then to the workstream whose link holds that number (`workstreams.story_number`, `GetWorkstreamForProjectStory`, `server/queries/workstreams.sql`); a story with no workstream is `workstream.story_has_none`, a 404 naming the story. A story form never falls back to an exact workstream-ID lookup. Any other reference is the legacy workstream ID, looked up exactly as before. Every `/workstreams/{id}` handler, the `run-log/stream` SSE route and the `workreads` resolver rebind the path ID through it first (`rebindWorkstreamRef` / `resolveWorkstreamRef`, `server/internal/api/story_ref.go`), so admission, FSM CAS and the `run:` / `merge:` / `prcreate:` singletons of every alias key on the one stored workstream ID.
- Workstream query and body parameters go through the same entry before use, and the IDs a response echoes are the stored ones: `workstream_id` on `GET /stories`, `GET /commits`, `GET /flow-runs` and `GET /projects/{name}/code-tool-calls`; `ws_id` on `GET /cost`; `workstream` on `GET /directives`, `PUT /directives/workstream` and `GET /reports/workstream-series` / `-stages`; `worktree_id` on every `GET /code/*` route and `POST /code/*/batch` query (`cbmForWorkstream`); `workstream_id` on `POST /events`, `POST /code/tool-calls` and `POST /agent-invocations/*`, resolved before the run-scope check (`resolveReportedWorkstreamID`); `entity_id` with `entity_type` `workstream` on `/active-invocations/*`; and `target_id` with `target_kind` `workstream` on chat sessions. The `{id}` of `GET /flow-runs/status/{id}` in a story form resolves to the story, whose flow runs include its workstream's; any other `{id}` is matched exactly against the project's stories and legacy workstream IDs.
- A `POST /events` body naming both a `workstream_id` and a `story_id` must name the workstream's own story: one naming another story, or any story for a workstream with none, is refused with a 422 before anything is written (`refuseStoryOutsideWorkstream`, `server/internal/api/mutations_events.go`). A workstream and its story are one identity, and a row is numbered by the story it names, where the reads keyed by the workstream's story would not find it. A run token meets the same rule in the run-scope check. Rows stored before the refusal keep their numbers.
- Clients: a client passes a story reference to the server as typed (GET /stories/{ref}: `resolveStoryTarget` in the CLI, `resolve_story_ref` in Python) and takes the workstream path only when the server refuses it as `story.ref_malformed`; every other refusal, `story.not_found` with its did-you-mean included, is shown as served. Display text shows the served `story_label`, or the stored id when none is served (`storyDisplay` in the CLI, `story_display` in Python). A view opened through an alias keys on the stored id the server returned, never the typed text. Only `hashd lineage` and `hashd lineage export` refuse a bare number, because their target also names a commit or a file; every other story-or-workstream argument accepts one (CLQ-466).

### Story workflow identity transition

The seven story workflow-ID families moved from the story's textual ID to its stored number without rewriting anything already in Temporal. The rule that governs both forms until the legacy one can be retired is below. **Dispatched operations and their visibility** has the mechanics: "New-form derivation of story workflow IDs" there.

- **New-form derivation.** Each of the seven families -- `plan:`, `edit:`, `plansplit:`, `arcproposal:`, `arcdecision:`, `storynote:` and `connectorevent:` -- keeps its prefix and its non-story segments and puts the story's stored `stories.number` in plain decimal, without padding, in the story segment: `plan:{project}:176` for the story whose number is 176, whichever label (`STORY-0176`, `BUG-0176`, `ARC-0176`) it carries. The number is read from the loaded story record (`db.Story.StoredNumber`), never from the text a caller supplied, through the `*NumberWorkflowID` builders and `temporal.StoryNumberSegment`. Every dispatch starts the new form only; `temporal.ParseStoryWorkflowID` reads both forms back, treating an all-digit story segment as new-form and any other as a legacy textual ID.
- **Both-forms dispatch check.** Every story-family start goes through `startStoryWorkflow` (`server/internal/temporal/story_workflow_id.go`). It describes the same operation's legacy-form ID before starting the new one. An open legacy execution refuses the start with the `WorkflowExecutionAlreadyStarted` error a same-ID conflict gives. A describe that fails other than not-found refuses with `dispatch.legacy_form_unconfirmed`, and a record with no stored number with `dispatch.story_number_missing`; neither starts anything. For `storynote:` and `connectorevent:`, whose reuse policy rejects a duplicate, a closed legacy execution of the same kind and occurrence refuses too, so an occurrence documented before the move is never documented again. Cancel, liveness, in-flight, housekeeping and janitor reads address whichever form is open.
- **Nothing recorded is rewritten.** Workflow histories, the IDs of in-flight workflows, persisted workflow inputs (each still carrying its textual `StoryID`) and every stored `stories.data.flow_run_id` stay as written. A legacy execution runs to its close under its legacy ID and is found there. A new planning execution records its new-form ID (`plan:{project}:{number}`) as `flow_run_id`, and planning reads probe the stored value first.
- **Retirement condition.** The legacy form may be retired only when the following operator-verifiable check holds for every project. For each of the seven prefixes, list from Temporal visibility every workflow ID of that project, open or closed, within the namespace retention (7 days, after which the engine has deleted the history anyway): the query `WorkflowId STARTS_WITH '<prefix>:<project>:'`, with no status filter. That prefix also matches the IDs of any project whose name extends `<project>` past a colon, registered or since removed, and an occurrence may itself carry colons, so neither the ID's text nor the registered project names can say where the project ends (`storynote:p:176:STORY-0176:pr_linked:https://x/pr/1` is a legacy ID of a removed project `p:176`, not a new-form ID of `p`). Ownership is read from the execution itself: each listed execution's persisted workflow input records its project (`project_name` in `PlanningInput`, `EditInput`, `PlanSplitInput`, `ArcProposalInput` and `ArcDecisionInput`; `project` in `StoryNotesInput` and `ConnectorEventsInput`), shown with the start event of `temporal workflow show`. An ID belongs to the project its input records, and its story segment is the text after `<prefix>:<recorded project>:` up to the next colon, or to the end for the five per-story families; the kind and occurrence after it are not read, whatever colons they carry. A listed ID whose recorded project is not `<project>` is still checked, as an ID of the project it records, removed or not. None of those story segments may be other than all decimal digits. An execution whose input cannot be read, or whose ID does not start with `<prefix>:<recorded project>:`, fails the check: the check errs toward keeping the legacy form, never toward retiring it early. A closed legacy `storynote:` or `connectorevent:` execution fails the check: it is what keeps its occurrence from being documented twice.
- **Retirement is deferred.** No change in this story retires the legacy form. The legacy builders, the both-forms gate, the both-forms probes and the legacy branches of `ParseStoryWorkflowID`, the janitor and the restart inventory all stay until a later, separately agreed change retires them once the check above holds.

## Story content ownership

Story responsibility is stored only in `stories.user_id`, distinct from content ownership below. Workstreams have no stored owner. The `workstream_read` SQL view joins their indexed `(project, story_number)` identity to the story and supplies that story's `user_id` to shared reads, including NULL for unassigned work. Filing uses the existing create-time acting-user attribution; API `AcceptStory` commits acceptance and `UpdateStoryOwner` together. The `/stories/{id}/assign` route writes the owner and records `story_changed` in the same transaction; for a linked workstream it also records `story_owner_changed` to retire archive authorization and refresh linked readers. Both publish after commit. A story-owner change advances its linked workstream's command generation in the same transaction, invalidating pending command authority. Assignment supersedes usage-limit retries and never changes a content lease. CLI legacy workstream aliases resolve to their story and use the story assignment endpoint, as TUI and Web do. There is no separate workstream assignment endpoint.

The TUI story footer and Web story controls display the actual owner-named assignment action. `i` assigns to the caller and does nothing when already assigned to them; release is a separate action. On a team server (connection status `mode == "team"`) the TUI footer also offers `I`, which opens a teammate picker over `GET /users`: a filter over the handles with the current assignee marked. `GET /users` keeps listing removed users, marked `removed`, so the names of owners they left behind still resolve; neither the TUI picker nor the Web picker below offers them. Choosing another teammate posts the handle through the same assign route and worker as `i`/`o`, under the same pending guard; Esc or the current assignee sends nothing, and the Assigned header changes only from the re-read. The Web story head carries the same picker as an "assign to…" menu beside the assignment button, in team mode only: each open fetches the rows fragment `GET /ui/stories/{project}/{id}/assignees` (over `GET /users`, current owner marked), and choosing another teammate posts `display_name` to the story's `/assign` action under the head's shared in-flight state, so the assignment button and `i` are withheld while it runs, a refusal lands on the head's error line, and the owner tag changes only from the re-read. Escape, outside click or the current owner sends nothing. Web shortcut help uses the existing Popover from More actions or `?`, preserves the opener on Escape, and leaves pointer focus alone on outside dismissal. Character keys are withheld while typing, submitting or using a floating surface. There is currently no Web character-shortcut enable/disable preference; this adoption does not introduce settings or remapping machinery.

`reqs.WithStory` reserves SQLite's writer before loading and joins existing transactions through `db.Queries.Write`, the one door for a write transaction: it takes the write lock at BEGIN, names the write, and refuses a database still busy after the wait as "Could not <write>: the database was busy" (503). No other code begins a write transaction; a test in `server/internal/db` scans for one. `MutateStoryContent` owns field persistence and indexed mirrors, and carries the row's `implemented_at_ns` unchanged; `MutateStoryContentStamped` is the same write for the one stamper of `implemented_at`, storing the stamp only as `implemented_at_ns` in its one `SaveStoryContent` statement. `TransitionStoryContent` combines snapshot validation, an FSM transition and its metadata. Eligibility belongs to the participating operation, not to another independently keyed lock.

Story abandonment is one function, `abandonStory` (`server/internal/api/abandon.go`), run by the close route after its pre-destructive checks and again, whole, by a re-run of the close on a story left `abandoning`. Each step is safe to repeat. A failed step answers through `abandonFailed`, which keeps the failed step's own Diagnostic and records it on the story's timeline.

Arc abandonment uses `arcAbandonmentRefusal` (`server/internal/api/story_arc.go`)
inside the reserved write: `abandonStoryInTx` joins `reqs.WithStory` for the
close route, and the generic transition's `TransitionStoryContentChecked`
callback runs the same check before its abandonment CAS. `ListStoriesByArc`
selects every child whose status is not `abandoned`, including `implemented`.
Child admission's `checkArcParent` takes the same SQLite writer reservation:
an admitted child blocks abandonment, and an abandoned Arc refuses admission.
Quick creation checks its parent inside the insertion transaction. The shared
`applyPlanSplitProposalTx` does the same after `CheckStorySnapshot` reserves the
writer, covering manual splits, split answers and `ApplyArcDecision` alike.
No lifecycle lock is involved: an Arc is never implemented, so it has no
workstream, and close has no forge, execution or teardown effect to run
before its abandonment write.
A refusal returns the existing HTTP Diagnostic with the Arc, every blocking
ID/status and complete recovery help, before event publication, teardown,
suggestion release, terminal documentation, WIP cleanup or run-directory
pruning. Childless Arcs and Arcs with only abandoned children still close
without changing child records. Close eligible children with `hashd close`;
finish delivered work through the child implementation/merge workflow and
`hashd story complete-arc` when eligible. Completion alone never qualifies an
Arc for abandonment, and no implemented-to-abandoned edge is added. Existing
inconsistent abandoned Arcs and attached children are preserved.

| Participating writer | Enforcement |
|----------------------|-------------|
| spec_mode admission (REQS/SPEC writers) | A REQS/SPEC writer that follows spec_mode acts only when the project's resolved mode admits it, read from `(*config.ProjectConfig).ResolveSpec` (`server/internal/config/spec_mode.go`) and never from whether a file exists. `config.SpecModeRefusal` refuses the REQS/SPEC document save and create routes, `hashd docs` (at dispatch and again when the docs run executes) and discovery (at admission and when it runs) in `external` and `none` (its help first naming the requirements source: `spec_paths` in `external`, no REQS/SPEC in `none`); there every REQS writer stands down on `SpecMode.HasDocuments`: the Planner REQS apply below (`reqs.ApplyPlanningAnnotationsDetailed`), `reqs.CleanupWipMarkersForStory` (strip and burn), `reqs.CleanupTerminalWipMarkers`, `reqs.ReconcileSplitScope` (and `reqs.SplitScopeFinished` owes nothing) and the merge archive's REQS burn. Each of those `reqs` writers rereads the mode under the REQS lock (`reqs.lockedSpecMode`), and a settings write leaving a mode with documents for one without holds that lock across its write (`api.refuseStrandingWipClaims`). In `local` each of those `reqs` writers -- and the WIP markers of the Planner REQS apply below, the sweep's push retries, `reqs.RecordRequirementBurned`'s locator, `reqs.SyncCheckout`, the pm refine and edit attempts and discovery's `reqs.ReadDocumentAtDefaultBranch` -- resolves `reqs.ResolveWorkspace` to the hashd-owned document store (`reqs.EnsureLocalStore`, `{ops_dir}/projects/{name}/documents/`) and commits there, as do the REQS and SPEC document routes (`api.documentLocation`); a writer whose snapshot predates a switch between `local` and `repo` decides from the current mode (`reqs.liveSpecConfig`) and, like `reqs.SyncCheckout`, resolves again under the lock (`reqs.lockedWorkspace`); recorded under `commitrecord.DocumentsRepository`, with no push, never touching the project repository's REQS; the merge archive's REQS burn and descoped-criteria append commit in the store too: `ArchiveRequirementsTarget` names `commitrecord.DocumentsRepository` on `reqs.LocalStoreBranch`, which `reqs.ResolveTargetRepoPath` resolves to the store, so on any runner the archive acquires it from the server Git service and publishes only there, whatever the archive's push setting (`mergeflow.ArchiveDelivers`), with `HandleRunnerGit` holding the REQS lock across that receive-pack, and its `requirement_burned` locator names it. The archive (and its M032 documentation publication) registers, generates and publishes SPEC in `repo` and `local` (`mergeflow.ArchiveAdmission`), in `local` in the store beside the REQS burn, through the same requirements destination, with nothing registered in a project repository; an archive finishes under the mode its documentation was prepared in and refuses a retry under a mode admitting other documents or another store (`ArchiveDocuments.Store`) while that documentation is unpublished. The runner reads its archive's spec_mode before the archive's records, and asks for the store that mode admits (`RunnerArchiveRead.Store`): the server answers only that store's REQS target (`ArchiveRequirementsTarget`) and SPEC path, whatever the current mode, so one store's settings never refuse an archive bound for the other. Naming the store creates nothing; `ServerGitAssignment` creates it when a runner fetches it, after the archive's spec_mode refusal, and serves it outside `local` only once it exists. The merge's managed-file sweep (`mergeflow.AutoCommitProjectFiles`) and the worktree editor's managed documents treat REQS.md and SPEC.md as workflow-owned only while `SpecMode.OwnsRepoArtifacts` holds (`repo` and `none`); a settings write moving the mode off `repo` is refused while REQS holds WIP claims. Semantics: WF.md, **Spec Mode**. |
| REST field/criteria edits and availability | `api.MutateStoryContent`, `reqs.StoryContentLocked`; authorization and eligibility checked inside the mutation. |
| Draft descope's criterion return (`descope-ac` on a draft) | `api.startCriterionReturn` admits the story's runner placement (`planningPlacement`; a refusal leaves the story unmarked), then marks the story (`pm.MarkCriterionReturnPreparing`, the preparation's execution ID under `criterion_return`) through `api.MutateStoryContent`, refused unless the story is as the route read it, before starting `criterionreturn:{project}:{number}`; every other criteria change is refused while the mark stands. The workflow's begin leg (`api.Server.BeginCriterionReturn`, after the runner check) and apply leg (`api.Server.ApplyCriterionReturn`, after the story's runner prepared the return) admit only a draft still marked by its execution and run with no transaction held; the begin leg settles a release that already landed without the runner. A no-text outcome checks REQS under `reqslock`, then descopes the criterion and records `ReturnNoText` in one `MutateStoryContent` write. A return of prose rechecks the mark, ownership and unchanged story, publishes directly through `reqs.ReconcileSplitScope` (which acquires `reqslock` itself), then runs one `MutateStoryContent` write (admitted only while the story is unchanged and `CanChange` passes as the requester) that descopes the criterion, records `ReturnRecorded` and removes the mark; nothing is held under `criterion_return`, and draft approval neither publishes nor resumes a criterion return. `workflows.RecordCriterionReturnOutcome` clears a mark that is still the execution's when the preparation did not finish, in the same transaction as its `operation_result` and `story_changed`. |
| Chat descope completion | Action params bind to the preparation's `flow_execution_id` before dispatch. `RecordCriterionReturnOutcome` completes pending actions in its outcome transaction with full review data. Binding to an already-completed preparation reconciles its exact recorded outcome; older completions cannot overwrite a newer execution. |
| Planner/edit acquisition and results | `reqs.AcquireStoryContent`, `pm.finishStory` / `failStory`; planning also matches the dispatch handoff marker, `content_owner` is supplied by the Temporal adapters, and `UpdateStoryStatusCAS` revokes it on stage exit. An acquisition that moves the story into `drafting` or `editing` records its pre-entry status and data (`reqs.ClaimOriginKey`, `reqs.NewClaimOrigin`) in the same write; every exit from those stages removes the record. Before its transaction `pm.finishStory` settles only its own owner's REQS-write marker (`reqs.SettleContentApplying`). `pending` is a restorable origin of `editing`: an edit whose recorded origin is `pending` (`pm.editReturnsToPending`) lands through `pm.finishStory` back in `pending` (`edit_complete`) instead of `draft`, and `failStoryAs` returns it there (`draft_fail`) with its prior content and no `failure_cause` instead of `draft_failed`, recording the failed `operation_result` and the dropped edit as for any edit. A refusal carrying an already-done answer whose reference verifies (`verifiedAlreadyDone`, through the close's `verifyCloseRef`) lands through the same `failStoryAs` exit in `already_done` instead (trigger `already_done`, `pm.alreadyDoneLanding`), storing the verified `types.StoryAlreadyDone` under `already_done` with no `failure_cause`; a reference that does not verify stays an ordinary refusal. A success leg that ended unreported goes to `pm.RunResultLost`, whose `failStoryAs` with `ownedOnly` writes nothing, feedback included, unless its execution still owns the story in stage. `pm.saveDroppedEdit` appends only a dropped-edit record, checks no owner, and is detached from cancellation so a stopping worker still saves the feedback. Planning carries the acquired prompt snapshot through result acceptance, reusing the edit prompt/criteria helpers. |
| Tracker target repository | `pm.ApplyTrackerTargetRepo` (`server/internal/pm/tracker_target_repo.go`), one `reqs.MutateStoryContent` write checked by `reqs.CheckContentOwner` for the planning execution (from `PlanningRoute`), or by `reqs.CheckStageOwner` for the edit execution in the stage it holds (`editing` or `arc_proposal`, the stage its capture also names), after `attachments.PrepareCaptures`. It records `tracker_target_repo` from the projection that execution's capture pinned for the story's `import_reference`, and sets `target_repo` only for a story with none, none preset, and a primary or active repo of exactly that name; it writes only when the record or the target changes. |
| Forced acceptance (`force_accept`, pending -> approved) | `POST /stories/{id}/approve?force=true&expected_updated_at=...` through `acceptStory` with the `forceAcceptEligible` precondition, followed in the same precondition by the size-verdict rule (`approve.size_verdict`, waived by `confirm_split=true`): status still `pending`, `updated_at` still the reviewed revision, no pending blocking clarification and every prerequisite `implemented` or `abandoned`, all re-read inside the same `reqs.WithStory` transaction as the CAS and the `story_changed` event row, so it and dependency release's `unblock` (pending -> queued) cannot both take the story. Open edit or planning workflows, or an in-flight check that cannot complete, refuse it before the write. The story read's `force_accept` availability row evaluates the same precondition for the Web. |
| No-changes close's met requirement (`abandon`) | `hashd close <story> --no-changes`: one `MutateStoryContent` write of `requirement_met` after the story's `abandon` transition, in the workstream close's transaction, so a refused abandon rolls it back; `reqs.burnsRequirement` reads it. |
| Retry, dependency release, timeout and failed dispatch | `TransitionStoryContent` checks the inspected/handoff row; the retry route records the story's pre-entry state (`reqs.ClaimOriginKey`) in its `retry` move to `drafting`, since the planner's later acquisition does not move the story; housekeeping rechecks editing expiry inside its mutation (`recoverEditingStories`, `server/internal/api/housekeeping.go`) and returns a timed-out edit to `draft`, or to `pending` when its recorded origin is `pending`, recording for an edit from any state, in the same write and before the owner goes, a `failed` edit `operation_result` and the feedback `pm.RunEditBegin` recorded in the entry's `reqs.ClaimOrigin` as a `timeout` dropped edit (`pm.RecordEditTimedOut`), beside the "editing timed out" `story_changed`. Dependency release reports a stopped story only after its failure transition commits. |
| Repository routing and workstream claim | `mutations_story_run.go`: snapshot check, row replacement, linkage and FSM transition commit before orphan cleanup or dispatch. |
| Split application | `applyPlanSplitProposalTx`: source snapshot, pending proposal and its server-stamped `source_content_hash`; manual extraction uses the current handler snapshot. The proposal itself is inserted by `RunPlanSplit` under `reqs.WithStory`, which rechecks in the insert's transaction that `SplitSourceHash` still equals the hash the proposal was planned from and that the content is not locked (`StoryContentLocked`), and otherwise inserts nothing and fails the split with `plan_split.source_changed`; an ordinary split holds no story ownership, the content hash is its whole fence. The operator's `POST /stories/{id}/answer` reaches it (a draft story, or an accepted one whose pending set is a breakdown proposal; any other answer on an approved story is refused before a write), and in autonomous mode the split step reaches it itself for the proposal of a split the autonomous size take requested (`PlanSplitInput.AcceptProposal`, `ActivityHost.AcceptSizeSplit` -> `Server.AcceptSizeSplit` -> `answerSplitProposal` with the breakdown rows only, under the answer route's admission). No clarification reaches it for an Arc: both answer routes refuse a `breakdown_proposal` on an arc-type story with a 409 before any write (`arcBreakdownAnswerRefusal`); requesting an Arc proposal by any entry supersedes the story's pending split proposal, which stays in the story's history marked as superseded by the Arc proposal. An Arc's children come only from its approved Arc proposal (`applyArcProposal`, through this writer); they are created `feature` with its `arc_id`, never Arcs; outside supervised mode a child waiting on nothing is inserted `pending` with an empty `depends_on`, and the approval's release leg (`ReleaseArcDecisionChildren`) runs `recoverStrandedDependents`, whose `unblock` release (`TransitionStoryContent`) queues it for planning; its planning-slot acquisition moves it to `drafting`. The recovery scan releases an empty list only for an Arc child: a story that predates `depends_on` reads `[]` from the column default and has no `arc_id`. |
| Arc proposal operation (`request_arc_proposal` / `cancel_arc_proposal`) | `server/internal/reqs/arc_proposal.go`, every write inside `reqs.WithStory` and every move through `fsm.TransitionStory`, each phase change recording `story_changed` in the transaction and publishing after commit. `ReserveArcProposal` re-checks the caller's eligibility rule (the API's `arcProposalEligibilityRefusal`) inside the write, records `ArcProposalSourceRevision` before writing ownership, moves draft/approved -> `arc_proposal`, inserts the queued `arc_proposals` row and sets `content_owner` to the execution through `MutateStoryContent`. Ownership lifetimes are one per-phase rule, `arcProposalHeld`, read by `arcProposalFence`: `content_owner` names the execution while the operation's work runs or waits on its exit (`queued`, `planning`, an unresolved `failed`, `needs_input`, `applying`) and is absent at `proposal_ready`, where the row's execution is provenance only and grants no write authority; at `editing` it names the agent edit's own execution once that acquires, decided by `arcProposalSourceEditFence`, not `arcProposalHeld`; the `pm:{project}` planning slot is a separate scheduler, held only while the plan step runs and never during review. `BeginArcProposalPlanning` (queued -> planning), `StoreArcProposal` (planning -> proposal_ready) and `FailArcProposal` (queued/planning -> failed, the whole Diagnostic) admit only the story's current row for that execution while the story is `arc_proposal` and `content_owner` is that execution; `StoreArcProposal` releases the story in the same write, removing `content_owner` through `MutateStoryContent` after its CAS, and also requires the source revision unchanged since the reservation, keys the children A, B, ... AA, ... in proposal order, resolves `depends_on` titles to keys and stores the whole proposal on the attempt's own row. `AskArcProposal` (planning -> `needs_input`), which `RecordArcProposalAnswer` takes instead of the store for a runner's validated result carrying `questions`, admits the same way and requires the same unchanged source revision; in one write it keeps `content_owner`, stores any proposal returned alongside the questions whole on the row as evidence (`AskArcProposalCAS`) -- its `needs_input` phase keeps it evidence, never a stored proposal, the review target or approvable (`ArcProposalCompleted`) -- and creates the questions as one round of blocking clarifications through `CreateArcQuestionRound`, bound to the row's `operation_id` and the asking execution; its publisher announces `story_changed`, then the round's `clarification_changed`, after commit. The same writes serve every attempt kind, each admitted only for the attempt's own execution while it is the effective row of the story's latest operation. For a revision attempt, or a retry whose chain (`retried_execution_id`) starts at one, `PrepareArcProposalInput` builds the plan_split revision input the story's runner plans from from the stored rows whole (`arcProposalAttemptPlan`: the target proposal row's stored proposal, the revision's guidance, the initial guidance and every earlier revision record with its target proposal row and status), and the revision store, `StoreArcProposal`, keeps every carried key, gives each new child the next key no child in the operation's history has used, stores each child's `derived_from`, refuses an unresolvable key or derivation as `arc_proposal.validation`, and writes the result on the attempt's own row as the operation's new review target, never the target proposal's row; a revision's failure writer is the same `RecordArcProposalFailure` / `FailArcProposal`, which leaves the attempt `failed` with its guidance and the target unchanged. The help recorded on a failed attempt, by `RecordArcProposalFailure` and by the request routes' recorded dispatch failures, has one builder, `ArcProposalFailureHelp`: a revision chain's retry, revision cancel, target read and target discard, or an initial chain's whole-operation cancel, retry and read, each with its CLI command and followed by the Arc proposal workspace, never a route or a concrete version: every Arc help line takes its command from one builder, `reqs.ArcProposalCommand` (`hashd show <story>`, approve, discard, revise, source edit, cancel and retry, each naming the story's project with `--project <project>`), which `TestArcProposalHelpNamesRealCommands` holds to the CLI's commands and flags. `CancelArcProposal` marks the current row cancelled, returns the story to the row's `origin_status` and then removes `content_owner` in one write, except for a revision chain over a stored target, whose cancel is the `cancel_arc_revision` row below; with no live operation it refuses with `ErrNoArcProposal`, a `proposal_ready` row is refused with `ArcProposalReadySource` (a stored proposal ends only by a decision), an `editing` row with `ArcProposalReadySource` and `ArcProposalEditingReason`, and an `applying` row with `ArcProposalApplyingSource` (its application may already have reached REQS). A reserve against a story already in `arc_proposal` is refused before the eligibility rule runs. A refused fence is `ErrStoryOwnership` (execution) or `ErrStoryChanged` (source revision) and writes nothing. `ArcProposalSourceRevision` hashes `SplitSourceHash`'s column fields and only the operator-authored data keys `arcProposalSourceKeys` lists, so ownership and run bookkeeping never change it; `SplitSourceHash` is unchanged. None of these writes touches the story's type, title, problem, criteria, non-goals, `depends_on`, `target_repo`, size estimate, REQS or clarifications, except that `AskArcProposal` creates its attempt's round and an exit ending an attempt in `needs_input` cancels that attempt's pending questions. An initial chain parked in `needs_input` reaches `cancel_arc_proposal` through this server availability rule (`arcProposalExitAvailability` reading the extended `arcProposalHeld`), not a new FSM row: `CancelArcProposal` ends it as it ends a failed one and, in the same write, flips the round's still-pending clarifications (`arc_execution_id` = the asking attempt) to `cancelled` through `CancelPendingArcClarificationsByExecution`, column and data `status` together, answered ones keeping their answers; it returns the flipped rows and the route publishes their `clarification_changed` after the `story_changed` publisher. Entry is `POST /stories/{id}/arc-proposal` and `POST /stories/{id}/arc-proposal/cancel` (`server/internal/api/story_arc_proposal.go`): the request refuses on `arcProposalRequestRefusal` (`arcProposalEligibilityRefusal`, then the edge's guards through `storyTransitionRefusal`, the rule its `request_arc_proposal` row reads) and on an open or unanswerable `arcproposal` workflow probe before `ReserveArcProposal`, then dispatches; a definite start failure, or an AlreadyStarted run whose memo names another execution, is recorded through `FailArcProposal`. The dispatch runs detached from the request once the reservation is written, and after the start the request re-reads the operation and, when its execution was cancelled meanwhile, cancels that execution's run. The cancel route with `discard=false` runs `CancelArcProposal`, which returns the cancelled execution, then cancels its run. Both cancels go through `cancelArcProposalRun`: only the open run whose memo names that execution, by its exact run ID, so a later request's run under the reused workflow ID is never stopped; every `arc_proposal` story carries the decision rows `discard_arc_proposal` and `approve_arc_proposal`, the `cancel_arc_revision` row and, in every phase but `proposal_ready` and while not `Revising`, a `cancel_arc_proposal` row, withheld at `applying` with `ArcProposalApplyingReason` and at `editing` with `ArcProposalEditingReason` (`arcProposalExitAvailability`). The CLI's `hashd story arc cancel <story>` (`server/internal/cli/story_ops.go`) posts this route, and the server decides between this cancel and the revision cancel. The Web workspace's cancel control (`POST /ui/stories/{project}/{id}/arc-proposal/cancel`, `web/internal/web/handlers_arc_proposal.go`) posts the cancel route. |
| Arc proposal revision cancel (`cancel_arc_revision`) | `reqs.CancelArcProposal`'s `Revising` branch, in the same `reqs.WithStory` write as the whole-operation cancel, reached by `POST /stories/{id}/arc-proposal/cancel` with `discard=false` (or omitted). The branch is chosen by `reqs.ArcRevisionCancelRefusal`, the one rule the story read's `Cancel revision` row (`arcProposalExitAvailability`) also reads: admitted while the effective row of the story's latest operation is a revision attempt, or a retry or resume whose chain starts at one (`arcProposalChainRoot`), in `queued`, `planning`, `failed` or `needs_input`, over a stored review target. `needs_input` is reached through this server availability rule, not a new FSM row, and for an attempt there the same write also cancels the round's pending questions (`CancelPendingArcClarificationsByExecution`, answered ones kept), which the route publishes as `clarification_changed` after `story_changed`. It takes the `cancel_arc_revision` self-edge through `fsm.TransitionStory` before the phase CAS, marks only that attempt `cancelled` (its failure Diagnostic kept), removes `content_owner` through `MutateStoryContent` and records `story_changed` in the transaction, publishing after commit. The target row is not written: `ResolveArcProposalAttempts` makes it effective again at `proposal_ready`, stale when the source changed, and `ArcRevisionStatus` reads the attempt's revision record `cancelled`. No Autonomous policy runs and no awaiting-decision marker is recorded. A `Revising` operation the rule does not admit is refused with `ArcRevisionCancelSource`, writing nothing. A revised operation with no chain left to cancel -- the cancel lost to the chain's completion, another cancel, or a later edit, approval or discard of the target -- is refused with `reqs.ArcRevisionStale` (`story.arc_proposal.stale`, naming its target proposal and fate and `GET /stories/{id}`) whatever the story's status, and so is a revise or retry whose attempt was cancelled during its dispatch (`arcProposalCancelledDuringStart`). The route then asks `cancelArcProposalRun` to stop the cancelled execution's run, and the write stands whatever that returns; the attempt's late output is refused by `arcProposalFence`. `hashd story arc cancel <story>` is the CLI's Cancel revision: the same post with no `discard` selector, which takes this branch while a revision chain's attempt is current. The Web workspace's Cancel revision control, offered only while this row is available and separate from its whole-operation cancel, posts `POST /ui/stories/{project}/{id}/arc-proposal/cancel` (`web/internal/web/handlers_arc_proposal.go`'s `CancelArcProposal`), its confirmation naming the read's `attempt_target_proposal_id`, the proposal that becomes the review target again. |
| Arc proposal discard (`discard_arc_proposal`) | `reqs.DiscardArcProposal` in one `reqs.WithStory` write, reached by `POST /stories/{id}/arc-proposal/cancel?discard=true` (`discard` is an explicit boolean verb selector defaulting to `false`, not a binding). `reqs.ResolveArcProposalBinding` resolves `op.Target` of `ResolveArcProposalOperation` inside `reqs.WithStory` and admits it under `arcProposalFence` at `proposal_ready` (the story with no `content_owner`), with no caller-supplied version or source revision. It also admits the operation's target behind a stranded revision chain (`reqs.ArcRevisionStranded`: the effective row a revision attempt, or a retry or resume whose chain starts at one, in `failed` or `needs_input`) when `arcProposalFence` admits that attempt at `failed` or `needs_input`, holding the story as `content_owner` (`discard=false` in the same stranded state ends only the revision through `cancel_arc_revision`). A queued or planning revision is still refused, and approve and revise are refused while any attempt is failed or in `needs_input`. When the latest operation's target already recorded `discarded`, the call is a replay that writes nothing; anything else is a `story.arc_proposal.stale` Diagnostic naming the operation's state, the current attempt when it is another, and the story's status once it has left `arc_proposal`, with `hashd show <story>` and the refused action's CLI command as help (`reqs.ArcProposalCommand`); the round answer's stale refusal keeps its own help. The admitted write records the decision through `DecideArcProposalCAS` (`proposal_ready` -> `discarded`, `decided_by` = the requesting user, `decided_at`), takes `discard_arc_proposal` to `origin_status` through `fsm.TransitionStory` (a ready proposal holds no `content_owner`, so there is none to remove), and records `story_changed` (published after commit). Behind a stranded revision chain the same single write first marks that attempt `cancelled` through `setArcProposalPhase`, a `failure_diagnostic` kept, so `ArcRevisionStatus` reads its revision record `cancelled`, cancels the pending questions of an attempt in `needs_input` (`CancelPendingArcClarificationsByExecution`, answered ones kept), and after the transition removes its `content_owner` through `releaseArcProposalOwner`; it records one `story_changed` and runs no Autonomous policy, and the route publishes the cancelled questions' `clarification_changed` after it. It keeps the story's source fields as they are at the discard, never restoring the proposal's planned-against source, touches no type, ID, child, dependency, REQS or other clarification and cancels no workflow. The `discard_arc_proposal` availability row reads the same resolver; with no stored proposal (queued, planning, failed, needs_input) it is withheld with `reqs.ArcProposalUndecidable`, except behind a stranded revision chain where it is offered beside `Cancel revision` and, for a failed chain, `Retry`. The CLI's `hashd story arc discard <story>` (`server/internal/cli/story_ops.go`) posts the cancel route with `discard=true`. The Web workspace's discard control (`POST /ui/stories/{project}/{id}/arc-proposal/discard`) posts the cancel route with `discard=true`. |
| Arc proposal revision (`revise_arc_proposal`) | `reqs.ReviseArcProposal` runs in one `reqs.WithStory` write under `reqs.ResolveArcProposalBinding` with `ArcProposalRevise`: resolves `op.Target` and admits it under `arcProposalFence` at `proposal_ready` with no `content_owner`, stale or not; a revise records no decision, so there is no replay. It refuses a request with no execution or with guidance that is empty after trimming. It inserts a queued `revision` attempt of the target's operation whose `target_proposal_id` is the resolved target's row id, whose `source_revision` is the story's `ArcProposalSourceRevision` at the write, whose `revision_guidance` is whole, and which keeps the target's initial `guidance` and `origin_status`; the target row is not written. It sets `content_owner` to the attempt's execution through `MutateStoryContent`, takes the `revise_arc_proposal` self-edge through `fsm.TransitionStory` and records `story_changed`, published after commit. A refusal is the `story.arc_proposal.stale` Diagnostic and writes nothing. Entry is `POST /stories/{id}/arc-proposal` (`server/internal/api/story_arc_proposal.go`): when the resolved story is in `arc_proposal`, the route takes the revise branch (`reviseArcProposal`) and refuses guidance empty after trimming with 400 (`story.arc_proposal.revise`); otherwise it requests a new Arc proposal (`requestArcProposal`). `reviseArcProposal` refuses on `arcProposalReviseRefusal` (the resolver with `ArcProposalRevise`, its stale refusal the 409) and on `arcProposalAttemptPreflight` before the write, then dispatches the attempt through `dispatchArcProposalAttempt`, which publishes the write's `story_changed` once the start is answered and settles a failed or refused start on the attempt. The `revise_arc_proposal` availability row, labelled "Refresh proposal" while the review target is stale (`arcProposalTargetStale`) and "Revise proposal" otherwise, is decided by the same resolver: offered only while that stored target is the effective row at `proposal_ready`, its note stating that guidance is required; withheld with `reqs.ArcProposalUndecidable` while an attempt that stored nothing is current, and with the stale Diagnostic's Explanation otherwise. A row the resolver admits is still withheld, with `openArcProposalRefusal`'s title, while the story's Arc proposal workflow (`arcproposal:{project}:{number}`, or a legacy `arcproposal:{project}:{story}` run started before the move to the number) is open or the probe cannot answer; the run's close observer (`observeArcProposalClose`) brings it back with one live `story_changed` frame and no `events` row. The CLI's `hashd story arc revise <story> -f <guidance>` (`server/internal/cli/story_ops.go`) posts this route with the guidance whole (inline text, or a client-side file's content); blank guidance is refused before any request. The Web workspace's Revise / Refresh control, offered only on this row and labelled as served (`POST /ui/stories/{project}/{id}/arc-proposal`, `web/internal/web/handlers_arc_proposal.go`, distinguished from an initial request by `arc_decision=revision`), posts this route with the `guidance` as typed. |
| Arc proposal retry (`retry_arc_proposal`) | `reqs.RetryArcProposal` runs in one `reqs.WithStory` write under `reqs.ResolveArcProposalRetry`, the one rule the story read's `Retry` row (`arcProposalExitAvailability`) also reads: admitted only while the story is `arc_proposal`, the named attempt is the latest operation's current attempt and its effective row, `failed`, and still holds the story (`arcProposalFence` at `failed`); anything else is the `story.arc_proposal.stale` refusal (`arcProposalStale` with the attempt execution ID and no named proposal), naming the current attempt and its phase and writing nothing. It refuses a request with no execution or no named attempt before the transaction. It reads `db.ArcProposalSourceRevision` at the write, takes the `retry_arc_proposal` self-edge through `fsm.TransitionStory`, inserts a queued `retry` attempt whose `retried_execution_id` is the failed attempt and whose `operation_id`, `origin_status`, `guidance`, `target_proposal_id` and `revision_guidance` are copied from it (no target for an initial chain), with that `source_revision` and the requesting user, sets `content_owner` to the new execution through `MutateStoryContent`, taking over from the failed attempt, and records `story_changed`, published after commit. The failed row is not written: its phase, failure Diagnostic and transcript stay. Planning resolves the chain through `arcProposalAttemptPlan` / `arcProposalChainRoot` unchanged. Entry is `POST /stories/{id}/arc-proposal/retry` with `arc_attempt` (`server/internal/api/story_arc_proposal.go`): a missing or empty `arc_attempt` is a 400 (`story.arc_proposal.retry`) before anything is read; `retryArcProposal` admits through `arcProposalAttemptAdmission` (the resolver, then `arcProposalAttemptPreflight`, with the fresh-read re-check when the open-workflow refusal may be the winner's), persists the attempt under a new `arcproposal-` execution and dispatches it through `dispatchArcProposalAttempt`. The `Retry` row is offered only when the resolver admits the current attempt and `openArcProposalRefusal` passes, its note naming `arc_attempt`; it is withheld with the resolver's stale Explanation, and with the probe's title while the workflow is open or cannot be probed. The CLI's `hashd story arc retry <story>` (`server/internal/cli/story_ops.go`) posts this route with the `arc_attempt` its one story read serves (`attempt_execution_id`), refusing before the post when the read serves no operation or no attempt. The Web workspace's Retry control (`POST /ui/stories/{project}/{id}/arc-proposal/retry`, `web/internal/web/handlers_arc_proposal.go`), offered only while this row is available, posts this route with exactly the `arc_attempt` rendered from the read its confirmation showed (that read's `attempt_execution_id`), and sends nothing when it is missing or empty. |
| Arc question round answer and resume (`resume_arc_proposal`) | `reqs.AnswerArcRound` runs in one `reqs.WithStory` write. It admits the round only while its asking attempt is the current attempt, in `needs_input`, and still holds the story (`arcProposalFence` at `needs_input`); otherwise it writes nothing and refuses with a `story.arc_proposal.stale` Diagnostic naming the resume attempt when one already names the asking attempt in `resumed_execution_id`, else the stale refusal (`arcProposalStale` with the asking attempt execution ID and no named proposal). Each answer is saved verbatim through the `status='pending'` CAS (`UpdatePendingClarificationAnswer`) by `reqs.MergeArcClarificationAnswer`, which records when and by whom and never resolves an option selection; a question no longer pending refuses the whole write. Answers that leave the round partly pending resume nothing. Answers that complete it are refused, saving nothing, unless the caller ran the attempt pre-write checks (`reqs.ErrArcRoundCompletes`); with them the same write takes the `resume_arc_proposal` self-edge through `fsm.TransitionStory`, inserts a queued `resume` attempt whose `resumed_execution_id` is the asking attempt and whose `operation_id`, `origin_status`, `guidance`, `target_proposal_id` and `revision_guidance` are copied from it, planned against `db.ArcProposalSourceRevision` and requested by the answering user, sets `content_owner` to the new execution through `MutateStoryContent`, and records `story_changed`; the asking row is not written. The phase and the answered questions' `clarification_changed` are published after commit. `arcProposalChainRoot` follows a resume's `resumed_execution_id` as it follows a retry's `retried_execution_id`, so a resume plans, cancels, discards and fails (`ArcProposalFailureHelp`) as its chain, and a failed resume is retried through `retry_arc_proposal`. The admission rule is `reqs.ResolveArcRound`, which the write re-runs, the routes check before it and the `Answer questions` row reads. Entry is the two existing answer routes, no new one, through one handler, `(*Server).answerArcRound` (`server/internal/api/story_arc_round.go`): `POST /clarifications/{id}/answer` routes a row with `arc_execution_id` there before its superseded and pending checks, its restart-hold admission and `saveClarificationAnswer`, so an Arc row never reaches `resumeStoryAfterFinalAnswer` and a late answer to a cancelled question gets the stale refusal; `POST /stories/{id}/answer` routes there (`routeStoryAnswerToArc`), after its owner guard and blank check and before its own restart-hold admission, draft guard and `pendingBreakdownProposalClarifications`, when the story's latest operation has a pending round, the text answering every pending question of that round and no other clarification; when that latest round has nothing pending and the story no ordinary pending question, it refuses through `reqs.ResolveArcRound` on that round -- the 409 naming the resume, or the stale refusal naming the cancel, discard or later attempt that won -- under a restart hold as well; any other story takes the ordinary bundle answer. The handler guards the owner first; answers that complete the round as read before the write are admitted through `arcProposalAttemptAdmission` with `reqs.ResolveArcRound` as its refusal (restart hold, `openArcProposalRefusal`, config), so a refusal saves nothing, and answers another answer completes meanwhile (`reqs.ErrArcRoundCompletes`) are sent again with those checks run. The write runs with `requestingUserID` and a new `arcproposal-` execution, refusals mapped through `arcProposalAttemptErr`; an elected resume is dispatched through `dispatchArcProposalAttempt`, whose definite start failure moves the resume to `failed` with its Diagnostic and `ArcProposalFailureHelp` (`settleArcProposalStart`), and the response says the answers are saved, never to answer again, keeping the dispatch's own recovery (`arcRoundResumeFailed`): the settled failure's help names the resume's retry, while an unconfirmed start or a resume cancelled during its start keeps its own next steps. An incomplete answer publishes after commit and answers naming each unanswered question by ID and text. `arcProposalExitAvailability`'s `resume_arc_proposal` row, labelled `Answer questions`, is offered only when `reqs.ResolveArcRound` admits the current attempt, at `needs_input`, its note naming the two answer routes; it is withheld with the rule's stale Explanation otherwise. The TUI workspace's `a` form (`ArcProposalWorkspaceScreen`) and the Web workspace's Answer questions control (`POST /ui/stories/{project}/{id}/arc-proposal/answer`, `web/internal/web/handlers_arc_proposal.go`) send `POST /clarifications/{id}/answer` once per unanswered question, in round order, each with its own answer as typed. |
| Arc review-time source edit (direct) | `POST /stories/{id}/update-criteria` and `POST /stories/{id}/update-fields` through `(*Server).MutateStoryContent` (`server/internal/api/mutations_plan.go`) -> `reqs.MutateStoryContent`, the same writer as any direct field edit, with no proposal binding. Inside the edit's write, a story in `arc_proposal` is admitted by `arcSourceEditAdmission` (`server/internal/api/story_arc_proposal.go`): first the one held-story rule, `arcProposalRefusal` decided with the story's latest operation, which admits a source edit only at `proposal_ready` with no `content_owner` and an origin `StoryContentLocked` leaves editable (every lifecycle verb stays withheld in every phase; `queued`, `planning`, `failed`, `editing` and `applying` refuse naming the phase and `GET /stories/{id}`); then `reqs.AdmitArcProposalSourceEdit`, which resolves the story's current operation (`ResolveArcProposalOperation`) and admits `op.Target` at `proposal_ready` under `arcProposalFence` with no `content_owner`. Only an admitted edit skips the `StoryContentLocked` refusal. The write never touches the `arc_proposals` row or its stored proposal; its `story_changed` (recorded in the transaction, published after commit) says when the edit made vN stale. Edit and approval both run under `reqs.WithStory`, so an edit after an approval meets `applying` and is refused naming that phase. The `update_criteria` availability row reads the same rule and notes that the edit leaves the stored proposal as stored and makes it stale if the source changes. |
| Arc review-time source edit (agent) | The existing story edit route, workflow and PM section, with the story held in `arc_proposal` at phase `editing` (never the story `editing` status). `POST /stories/{id}/edit` (`server/internal/api/mutations_edit.go`): `StoryEditBody` carries no proposal binding; a held story is admitted by `arcProposalStartEditRefusal` (`server/internal/api/story_arc_proposal.go`: `arcProposalRefusal` for a source edit, then the origin status's own `start_edit` edge and guards through `storyTransitionRefusal`), entered by `reqs.EnterArcProposalSourceEdit` on the current operation, and dispatched through `temporal.DispatchEdit` with `EditInput.ArcSourceEditEnteredAt` naming the editing generation; a failed dispatch ends the phase through `EndArcProposalSourceEdit` with the dispatch's Diagnostic. The `start_edit` row (`arcProposalStartEditAvailability`, "Edit source requirements") reads the same rule; the Web UI offers it as that row's control, and the CLI form is `hashd story edit <ID> -f <feedback>` (`newStoryEditCmd`, `server/internal/cli/story_ops.go`). In `server/internal/pm`, `RunEditBegin` acquires through `AcquireArcProposalSourceEdit` (stage `arc_proposal`, the prompt snapshot shown with the origin status) and a blocked begin ends the phase; `finishStory` writes the content as an ordinary edit does and, instead of an FSM transition, ends the phase with `EndArcProposalSourceEdit` in the same transaction; `failStoryAs` (failure, refusal, `RunResultLost`) ends it at `proposal_ready` with the whole Diagnostic in `edit_diagnostic`, its recovery step the Arc review's (`ArcSourceEditRecoveryHint`), never `hashd story edit`; a late result fails the owner and phase fence and writes nothing; the workflow takes no size offer. Housekeeping (`recoverArcProposalSourceEdits`, `server/internal/api/housekeeping.go`) ends an acquired edit past `editingTimeout` (from `editing_started`), recorded as timed out, and an unacquired entry once its start window (`arcDecisionStartSettled` on the entry's `phase_changed_at`) has passed and `temporal.EditWorkflowID` is confirmed not open, recorded as never started. The operation writes are `server/internal/reqs/arc_proposal.go`'s, each inside `reqs.WithStory` recording `story_changed` for publication after commit: `EnterArcProposalSourceEdit` admits the current operation through `AdmitArcProposalSourceEdit` and moves `proposal_ready` -> `editing` through `BeginArcProposalSourceEditCAS`, conditioned on the admitted ready generation's `phase_changed_at`, clearing `edit_diagnostic`, writing no owner; `AcquireArcProposalSourceEdit` sets `content_owner` and `editing_started` only while the operation is `editing` in that generation and unowned (`arcProposalSourceEditFence`); `EndArcProposalSourceEdit`, named by that owner or, before any acquire, by the generation alone, moves `editing` -> `proposal_ready` through `EndArcProposalSourceEditCAS` with a failure whole in `edit_diagnostic` and removes `content_owner`, `editing_started` and `content_applying`; while the row it reads carries `content_applying` it holds that REQS lock across the write and refuses (`fsm.GuardFailed`) while the lock is held or unverifiable, so no caller decides the marker from an earlier read. A late or foreign owner, another generation or another phase is `ErrStoryOwnership` and writes nothing; `ResolveArcProposalBinding` admits no decision and `CancelArcProposal` refuses at `editing`. |
| Arc proposal approval (`proposal_ready` -> `applying`) | `reqs.BeginArcProposalApply` in one `reqs.WithStory` write, reached by the Arc decision service `(*Server).approveArcProposal` (`server/internal/api/story_arc_decision.go`): `POST /stories/{id}/approve` takes the Arc branch when the resolved story is in `arc_proposal` (without `force`, which stays on the ordinary branch so `arcProposalRefused` refuses it), and also for an `approved` story whose latest Arc operation is `approved` with its REQS scope write still owed (`arcDecisionOwedScope`). `reqs.ResolveArcProposalBinding` resolves `op.Target` and admits `proposal_ready` and `applying` with no source-revision freshness refusal (a stale ready proposal is approved and applied): at `proposal_ready`, only while the approval's probe before the write found no `arcdecision` run of the story open (an open one refuses 409 and an unanswered probe 503, writing nothing) and only in the ready generation read before that probe (`BeginArcProposalApplyCAS` is conditioned on its `phase_changed_at`; a generation written since refuses 409), `BeginArcProposalApplyCAS` moves the operation to `applying` recording the decider (`decided_by`, or `decided_by_policy` for the Autonomous policy) and clearing an earlier attempt's `decision_diagnostic`, and the same write sets `content_owner` to the operation's execution through `MutateStoryContent`, refusing a story that has any owner, with `story_changed` published once the `arcdecision` start is answered; at `applying` nothing is written, and an open run of another execution or an earlier attempt refuses the retry with 409; an `approved` operation replays its `child_story_ids`. A definite start failure of a fresh approval (refused, never attempted, or held by another execution's run) writes through `reqs.ReturnArcProposalStartToReady`, which returns the operation to `proposal_ready`, releasing `content_owner` in the same write, only while its start window (`arcDecisionStartSettled`) is open as that transaction reads it and otherwise records the failure at `applying`; an approval at `applying` inside that window dispatches nothing, so no competing application can run while the operation may still return to ready. Any other start failure -- a retry's, one held by the execution's run of an earlier applying attempt, or one whose run may be the execution's own -- through `reqs.RecordArcProposalApplyFailure`. The run's input and memo carry the applying attempt (`ApplyingSince`, the applying write's `phase_changed_at`); an AlreadyStarted run stands as this approval's start only when its memo names this execution and this attempt. `reqs.CancelArcProposal` refuses an `applying` operation. At `proposal_ready` the `approve_arc_proposal` row's note states each proposed child's mode-derived consequence from the shared plan-ready rule (`arcChildPlanReady`), and a mode that cannot be read withholds the row and refuses the approval with 409, writing nothing. The CLI forms are `hashd story arc approve <story>` (`server/internal/cli/story_ops.go`) and `hashd approve <story>` (`server/internal/cli/approve.go`), both posting `POST /stories/{id}/approve?project=...`. The Web workspace's approve control at `proposal_ready` and its retry control at `applying` both post `POST /ui/stories/{project}/{id}/arc-proposal/approve` (`web/internal/web/handlers_arc_proposal.go`), which sends this route with only `project`. |
| Arc proposal Autonomous approval | The `arcproposal` workflow's leg after a stored proposal (`autoApproveArcProposal`, `server/internal/temporal/workflows/arc_proposal.go`) calls `ActivityHost.ApproveArcProposalAutonomously`, wired to `(*Server).ApproveArcProposalAutonomously`, which reads the mode through `config.LoadProjectConfig` + `EffectiveAutonomy` and, in `autonomous` mode, approves the stored proposal through `approveArcProposal` with the decider `decided_by_policy` and `onlyExecutionID` set to the policy's `executionID` (checked inside `BeginArcProposalApply`'s `admitReady` seam so the policy still approves only the row it judged); any other mode writes nothing. An unreadable config, a refusal by the decision service, and the leg's exhausted retries, write through `reqs.RecordArcProposalReadyDiagnostic` (`RecordArcProposalReadyDiagnosticCAS`, stays `proposal_ready`) inside `reqs.WithStory` under `arcProposalFence` at `proposal_ready` (the story with no `content_owner`; the execution names the row as provenance), the Diagnostic whole in `decision_diagnostic` and `story_changed` published after commit; a fence refusal writes nothing. It never discards and touches no clarification. |
| Arc proposal application (`approve_arc_proposal`) | `(*Server).applyArcProposal` (`server/internal/api/story_arc_decision.go`), `applyPlanSplitProposalTx` under `arcDecisionSplitBinding`: its database half in one transaction, then its REQS half. Admission is `reqs.AdmitArcProposalApplication` inside the transaction: `arcProposalFence` at `applying` for the operation's execution (holding the admitted row for the whole asynchronous application with no stale-source refusal; planner store paths keep their `ArcProposalSourceRevision` ownership checks unchanged), with no `StoryContentLocked` refusal. The binding's `prepareSource` converts the source through `retypeToArc` (expected-type CAS, same ID) before the children's type, Arc link and plan-ready rule are read; story numbers are allocated only here, for exactly the proposal's children; `depends_on` resolves from child keys to the allocated IDs, refusing a dependency on the source or an unknown key. The transaction checks the scope with `reqs.CheckSplitScope` (stale refuses the write); the REQS half, after the commit, is `reqs.ReconcileSplitScope` with provenance `hashd-arc-decision: <project> <story> <execution>`, recorded through `commitrecord`; intent capture is `intentcapture.RecordApplication` for the source and every child against the row's `intent_capture_id`. The finish, on the transaction's queries, is `reqs.ApproveArcProposal` (`approve_arc_proposal` to `approved` through `fsm.TransitionStory`, `content_owner` removed through `MutateStoryContent`, `ApproveArcProposalCAS` applying -> approved with `decided_at` and `child_story_ids`, the decider left as the applying write recorded) plus `RecordStoryChanged` for every child, all published after commit. An `approved` row, approved by this attempt or a competing one, answers with its recorded mapping and writes nothing but a REQS half not yet finished (`FinishArcDecisionScope` over `reqs.SplitScopeFinished`: the scope commit its write recorded in the upstream's history and no intent of its write open). A repeated approval of an `approved` row whose REQS half is written after the decision (`reqs_scope_after_decision`, a REQS scope in the proposal) runs no git: it dispatches the `arcdecision:{project}:{number}` run, whose apply leg makes that check and finishes the write, or names the run already open for the execution and dispatches nothing. The scope commit is recorded as the decision's (`arcDecisionActor`: the deciding user, or the system for a policy decision). A breakdown proposal accepted through `hashd answer` finishes an unwritten REQS half the same way when answered again (`FinishAcceptedSplitScope`). Failures return `splitApplyReach`: `splitStoppedBeforeReqs` or `splitReachedReqs`. |
| Arc decision apply run (`arcdecision:{project}:{number}`; the legacy `arcdecision:{project}:{story}` for a run started before the move to the number) | `ArcDecisionWorkflow` (`server/internal/temporal/workflows/arc_decision.go`). The apply leg calls `ActivityHost.ApplyArcDecision`, wired to `(*Server).ApplyArcDecision`, which runs `applyArcProposal` and returns a 4xx refusal as outcome data with whether REQS may hold its scope commit; every other failure is retried by the leg's RetryPolicy. The record leg writes through `reqs.ReturnArcProposalToReady` (a first-attempt refusal before REQS, with no scope commit recorded for the decision's REQS write, keyed by its provenance, once its open intents are resolved (`arcDecisionEarlierReach`, `reqs.SplitScopePublished`): `ReturnArcProposalToReadyCAS` applying -> `proposal_ready`, decider cleared, `content_owner` removed in the same write) or `reqs.RecordArcProposalApplyFailure` (a later or post-REQS refusal, or exhausted retries: `RecordArcProposalApplyFailureCAS`, stays `applying`), each inside `reqs.WithStory` under `arcProposalFence` at `applying` for the input's version, both CASes conditioned on the input's applying attempt (`phase_changed_at = ApplyingSince`) so a late record of an earlier attempt writes nothing, the Diagnostic whole in `decision_diagnostic`, and `story_changed` published after commit; a fence refusal writes nothing. After a committed apply the release leg calls `ActivityHost.ReleaseArcChildren`, wired to `(*Server).ReleaseArcDecisionChildren` (the `recoverStrandedDependents` pass, which there waits for the pass's backgrounded planning dispatches and names a refused one failed), then `reqs.RecordArcChildRelease`, which rewrites only the approved row's `child_story_ids` per-child release record through `RecordArcChildReleaseCAS` on the mapping it read and emits `story_changed`; it creates, moves or removes no story. |
| Arc type change | `retypeToArc`, run only by an Arc proposal's approval (`arcDecisionSplitBinding`'s source preparation, inside the split apply's transaction): `UpdateStoryType` conditions on the type read and the story's `size_estimate` is deleted in the same write. Adding a child (`/plan/quick` with `arc_id`) reserves the Arc and re-checks `arcChildRefusal` (an Arc, neither abandoned nor complete) in the write that inserts the child. Web: the story read's `request_arc_proposal` row alone offers an Arc -- offered, the Plan as Arc item links to the Arc proposal workspace's request form; withheld or absent, the item is not shown. |
| Size offer (take) | Read side: `storySizeOffer` on the single-story read decides `size_offer` from the stored `size_estimate` and the action's own refusal -- `arcProposalEligibilityRefusal` for an Arc, `splitRefusal` for a split -- so the offer and the route agree. `GET /dashboard`'s story-row `arc_recommended` reads the same Arc rule (`arcOfferAdmitted`), so it is true exactly when the detail read serves kind `arc`. The dashboard reads every story's workstream count once per request (`CountWorkstreamsPerStory`) and hands it to that same rule in place of the per-story read; a failed read refuses every row the way an unreadable per-story count does. Every arc-type row also carries `arc_progress` {`children`, `implemented`}, by the single-story read's Children rule (`ListStoriesByArc`: `arc_number` is the Arc's number, status not abandoned), implemented children counted though the dashboard lists only active stories; a non-Arc row carries none and a childless Arc zeros. The counts come from one query per request (`CountArcChildrenByArc`, `dashboardArcProgress`, none when no row is an Arc), read inside the same `reportSnapshot` as the rows, so the two describe the same moment. When a listed row's `arc_number` links an Arc the response does not list on its own -- owned by someone else under `owner=mine`, or implemented or abandoned -- that Arc's row is appended after the listed rows, built by the same row path (owner, Arc facts, `archive_unfinished`, `arc_progress`) and marked `parent_only`; a row listed on its own merits is never marked. The parent rows come from one read per request by number (`ListStoriesByProjectNumbers`, `dashboardArcParents`, newest first, none when every linked Arc is listed) after the owner filter, not owner-filtered and in the same snapshot; an Arc link naming no story in the project adds no row, and a failed read is logged and adds none rather than failing the dashboard. Every unfinished non-Arc row whose `arc_number` is an Arc row's in the response (listed or `parent_only`) also carries `dependencies` {`waits_on`, `waiting`, `tucked`, `unblocks`, `cycle`}; Arc rows, stories in no Arc and implemented or abandoned children carry no key. `dashboardArcDependencies` decides them in the same snapshot as the rows from at most two batched reads, none when no row is such a child: `ListStoryDependencyRowsByArcNumbers` (every story of those Arcs, in any status, so an implemented or unlisted child still counts as in the Arc by its stored `arc_number`), then one `ListStoriesByProjectNumbers` (`storyref.Targets`) over the numbered prerequisites the first did not return. Each `waits_on` entry follows `fsm.ParseDependsOn` order and marks `in_arc`, carrying the prerequisite's status (or `blank` / `unknown`) only outside the Arc; `waiting` is `!fsm.ClassifyStoryPrerequisites(...).Satisfied()` over the entries that are not abandoned (true on a cycle); `tucked` is some in-Arc prerequisite and no cycle; `unblocks` names the Arc's non-abandoned children (the `ListStoriesByArc` rule, so it agrees with `arc_progress`) whose `depends_on` lists the story, listed or not; and `cycle` names the members of an in-Arc dependency cycle (a strongly connected component, or a self-dependency), oldest first. An abandoned story is treated as gone: it is in no Arc, adds no edge, unblocks nothing, and as a prerequisite is named with status `abandoned` but does not hold a story waiting. An unreadable `depends_on` among those Arcs' stories fails the request through the endpoint's ordinary error path. After the row loop, `dashboardOrderArcChildren` puts each Arc's listed children in dependency order (`arcChildOrder`), refilling only the slots those children already hold, so rows outside Arcs, Arc rows and `parent_only` rows keep their indices; it runs after the loop because `arc_recommended` and the `parent_only` test index read positions. Placement uses only listed rows and reads `tucked` and the `in_arc` entries from the served `dependencies`: an untucked child, a cycle member, a finished child and a tucked child with no listed in-Arc prerequisite are roots in read order; every other child follows its anchor, the listed in-Arc prerequisite that comes last in the final order, and children of one anchor follow it in read order (the order is a forest's pre-order). The Arc attention labels read only served facts: "Arc proposed" is `arc_recommended`, and "Arc draft" is the row's (or the story read's) `arc_proposal_phase` at `proposal_ready`, on the TUI and Web alike. Every arc-type row is marked "Arc" whatever its status, unless an attention label already leads it ("Arc draft" on the TUI; any server label on the Web), and shows its `arc_progress` as "n of m implemented" ("no children yet" for none). A `parent_only` row is an Arc shown only to head listed children -- under `owner=mine` this is how an Arc the operator does not own appears above their own child -- and is not itself a match: it takes no shortcut key, is not counted, and alone does not end the empty state. The TUI dashboard (`story_display_order`, `packages/hashd-tui/src/hashd_tui/watch/dashboard.py`) groups each Arc's listed children nested under it, the group placed where its earliest member reads; a child whose Arc is not among the rows stays top level. Space on an Arc row heading children, or on one of them, collapses or expands that group (▾ expanded, ▸ collapsed); the choice is held for the life of the dashboard screen, across refreshes and the mine toggle, and every Arc starts expanded. The Web dashboard places rows into its sections as before, then groups them under their Arc per section (`groupByArc`, `web/internal/service/http_service_dashboard.go`): a child stays in its own section, drawn only indented under its Arc; the Arc heads it there with its own row when that row is in the section, else as a parent; and a `parent_only` row is drawn only as a parent, never as a row of its own nor counted as one of the section's stories. The tree comes from the one (owner-filtered) read. Each Web Arc group has its own collapse toggle (`dashboardArcGroup`, `web/internal/web/section_dashboard_list.templ`) hiding only that Arc's children in that section; the choice is remembered per browser by project, section and Arc (`hdDashboardArcOpen`, `static/dashboard-layout.js`, localStorage), survives the live refresh's morph, and defaults to expanded. Write side: the operator's press is the offered route itself, `POST /stories/{id}/split` with no indices (the agent leg: `splitRefusal`, then the workstream's human-edit admission, then `dispatchPlanSplitFlow`) or, for an Arc, the Arc proposal request (`POST /stories/{id}/arc-proposal`, `hashd story arc`); no separate endpoint. The autonomous take (`TakeSizeOffer`) decides from `sizeOfferDecision` and takes a split through `requestSplit` with `AcceptProposal`, and an Arc through `requestArcProposal` with `loadStory` (it acts for the project): a `request_arc_proposal` request under the request route's own admission (`arcProposalRequestRefusal`, `arcProposalAttemptPreflight`, `ReserveArcProposal`), never a retype. A refusal before the reservation is written is a skip. After it, the take is taken whatever `dispatchArcProposalAttempt` returns -- a failed start (recorded on the operation), an unconfirmed one (the attempt stays queued and nothing is recorded on it) or a cancel during the start -- and is never retried: `workflows.SizeTake` carries the request's Diagnostic whole, and `RecordSizeOfferOutcome` writes its explanation and cause, help and data on the `size_offer` operation_result. `splitRefusal` is the split route's refusal before either leg: content locked, holds (`executionHoldRefusal`), `checkArcBreakdown`, a pending `breakdown_proposal`, and an open plan-split workflow (`runningSplitRefusal`, a Temporal probe bounded by `temporalProbeTimeout`; an unanswerable probe refuses the agent leg with a 503 but not the manual leg, which is database-only; a split requested earlier carries the story's source hash at request, so if still queued it refuses to plan against content written since (`plan_split.source_changed`), and if already planning its proposal is refused at insert, and at apply if one was inserted earlier; the hash covers the whole story data, so a bookkeeping write during a long queue wait can refuse a split that did not need it, visibly and conservatively). Planner writes replace the estimate in their own write, and applied amendments, the split apply and an Arc proposal's approval remove it in theirs; a direct operator edit (`MutateStoryContent`, behind update-criteria and update-fields) leaves it unchanged. Web: the same `request_arc_proposal` row governs the Arc press, never the split's -- offered, it links to the Arc proposal workspace's request form; withheld, no press is shown and the row's reason is; absent, no press is shown. |
| Dependency edit | `POST /stories/{id}/dependencies`: `decideDependencyEdit` decides on one read (preview) and again on the write's own read inside `reqs.WithStory` (apply), so a preview is advisory. The whole resulting list is validated (`storydeps.ValidateKeepingClosed`: any story may keep an abandoned prerequisite it already lists; a newly added one is refused); the column, the data mirror, the `park_for_prerequisites` transition (draft and draft_failed) or the handoff's own `unblock` transition to `queued` (a pending story whose list is now satisfied, an emptied list included; its planning-slot acquisition moves it to `drafting`), and `story_changed` land in one write. A release refuses before writing when `PlanningDispatchReady` declines; the park evaluates the edge's guards in the write (`storyTransitionRefusal`); planning is dispatched inline after commit, and a failed dispatch is recorded and reported by storydeps' typed classification with the story's re-read state: already running is `released`, a proven refusal `release_failed` (draft_failed), anything else `release_unconfirmed` (still queued). The `edit_dependencies` availability row evaluates the same state rule (`dependenciesStateRefusal`). |
| Arc completion (`complete_arc`, approved -> implemented) | `POST /stories/{id}/complete-arc` through the generic story transition, whose guards (`arc_is_complete`: every non-abandoned child's requirement met, `implemented` or `closed_by_person` (`fsm.StoryRequirementMet`); `arc_prerequisites_finished`: no prerequisite holds the Arc back, the rule `story_prerequisites_approvable` applies to an Arc's approval) are evaluated inside its write after the writer reservation (`reqs.TransitionStoryContentChecked`), so a child inserted concurrently is seen, and a prerequisite list changed concurrently fails the write's snapshot check; the post-commit handoff releases stories waiting on the Arc as for any story reaching `implemented`. Server-initiated: `completeArcsAfter` (`server/internal/api/story_arc_completion.go`) runs after a story's committed move to `implemented`, `closed_by_person` or `abandoned` and evaluates its own Arc and every Arc whose `depends_on` lists it; `completeArcIfDone` runs `complete_arc` through the same generic transition write (`applyStoryTransition`) for an `approved` Arc with no `content_owner`, acting as the server (no `guardOwner`). A `draft` Arc with no `content_owner` is first accepted by `acceptDraftArc` only when the rule already passes: `acceptStoryWrite` (`server/internal/api/mutations_ownership.go`, the guarded transition and record that `acceptStory` wraps with its `guardOwner` check and `updateStoryOwner` owner assignment) moves it draft -> approved through `accept`, judging `arc_is_complete` and `arc_prerequisites_finished` (`arcCompletionRuleFailures`) and the edge's `story_prerequisites_approvable` inside the write, with no ownership check and no owner change, and records its own `story_changed` (status `approved`) in the same transaction; `complete_arc` then runs as a second write on the re-read Arc, recording its own `story_changed`. A draft Arc whose rule fails is left draft with nothing recorded; a completion that fails after the accept committed leaves the Arc accepted for the next evaluation. Call sites: the generic transition's post-commit effects (`storyTransitionCommitted`, so the operator's complete-arc cascades to dependent Arcs), the close route's abandon or `closed_by_person` close, and the cancel route's queued abandon and `cancelPlannerCall` when the restored status is `abandoned`, and the merge archive's `finalizeStory` through the `CompleteArcsAfter` binding (`api.Server.CompleteArcsAfter`, which reads the story detached), run in the background on a detached context so its time is never the archive activity's, and the housekeeping sweep's stranded-dependent recovery leg (`reconcilePlanningForHousekeeping`, after `recoverStrandedDependents`) through `completeFinishedArcs`, which reads the project's stories once and evaluates every `draft` or `approved` Arc, the catch-up for an Arc whose rule already passes with no trigger left; a recorded fault adds to the sweep's error count, including one recorded on a dependent Arc a completion evaluated in turn (`storyTransitionEffects.arcFaults`), and a refusal or lost race does not. A guard refusal by its rule or a lost race (`reqs.ErrStoryChanged`, already implemented) records nothing; any other fault -- a write fault, a guard read fault (`fsm.GuardResult.Err`, never serialized), or a post-commit fault the completion's effects report (`storyTransitionEffects.fault`: the `story_changed` record; `storyTransitionEffects.handoffFault`: a dependency handoff fault that left its children pending -- a failed step or a non-deferred `storydeps.DispatchSurfaceUnavailableError`; a step that failed after its child left pending (`storydeps.StepError.Released`, the unrecorded dispatch failure) is a `fault`, while a `storydeps.DispatchDeferredError` restart hold records nothing) -- is logged and recorded as a failed `arc_completion` operation_result on the Arc, on a context detached from the request and bounded by `dispatchCancelBudget`. Every completion records a succeeded `arc_completion` row in `storyTransitionCommitted`, which retires a standing failure. A failure that is the handoff's alone carries `dependency_release_of` (`arcDependencyReleaseKey`) and the story read retires it (`operationResultRetireSignals.DependentsReleased`) once `storydeps.PendingDependents` of the Arc is empty, since the stranded-dependent recovery writes nothing on the Arc. A check that fails before it knows an Arc to record on (the story unreadable, or the project scan failing for a story with no Arc of its own) records on that story with `arc_check_of` (`arcCheckOfKey`), and the story read retires it (`operationResultRetireSignals.ArcsSettled`) once no Arc the story finishes is still `approved`, or still `draft` with the rule passing, since the completion that answers it records its success on the Arc. The close route defers the evaluation right after its abandon or closure commits, so a failed event record does not skip it; the cancel route (queued abandon, and `cancelPlannerCall` returning the abandoned story) runs it in a deferred step after releasing its execution admission, on the request context, because the handoff's `PlanningDispatchReady` -> `HoldInForce` takes the hold gate's read lock that the admission holds. |
| Story closure (`close_by_person`, -> closed_by_person; `abandon` with a reason, -> abandoned) | `POST /stories/{id}/close` with a `ref` (`registerStoryCloseRoute`, `server/internal/api/mutations_story.go`; verification in `server/internal/api/story_close_ref.go`). The ref is verified before anything changes: the forge read (`forge.ResolvePRReference`) or the git reads (`mergeflow.ReadCommit`, `mergeflow.ReadAncestry` on the story's target repository's local default branch, no fetch; the commit the story's `already_done` record verified on that same branch is admitted on the record, not read again) run before `lockProjectLifecycle`, and a story reference is resolved there and checked again under the lock. `closeStoryByPersonInTx` writes the `types.StoryClosure` record (story data key `closure`) through `reqs.TransitionStoryContent` in the `close_by_person` transition's own write, inside the linked workstream close's transaction (`closeWorkstreamFully`'s `closeTxHook`) when there is one, and records `story_changed` there, its publisher run after commit. Without a `ref`, a close given a `reason` (a no-changes close's included) stores the record as kind `abandoned` -- the requesting user, when and the reason, with no reference and no merge: `abandonStoryInTx` writes it through `reqs.TransitionStoryContent` in the `abandon` transition's own write, on the story `reqs.WithStory` reserved and read, once the Arc abandonment refusal (`arcAbandonmentRefusal`) has passed on it, inside the linked workstream close's transaction when there is one, and records the `story_changed` carrying the reason; a close given no reason makes the plain `abandon` transition and stores none. Its kind `forge_merge` and `merge` evidence are the PR watch's human-merge path's, which shares the record: the merge archive's `mark_story` record (`stageArchiveEffect`, `server/internal/api/runner_stage_archive_effects.go`), when the workstream's newest `merge_landed` row names a `forge_merge_id`, or an `external_merge_reconciled` link was committed with the external transition before execution stopped ahead of that row (whichever dispatch runs the archive, a janitor re-run or `hashd merge` included), builds it from that `pr_merged_on_forge` record (`landedForgeMergeClosure`, `server/internal/api/prwatch.go`) and `mergeflow.MarkArchiveStoryIn` writes it with the `close_by_person` transition (from `approved` or `implementing`) in one `reqs.MutateStoryContentStamped` write, recording the `story_changed` that carries `forge_merge_closure`. Every story read serves the record whole as `closure`. A person-backed external merge burns requirements and raises the existing `forge_merge` alert once; interrupted or refused archive recovery reuses that evidence. Hashd's full merge flow, including auto-merge, and manual completion of an unattended merge retain `implemented`. Canonical evidence records hashd's auto-merge decision at the merged head; retiring its completed notice preserves that provenance. Both command observation paths apply the forge bot-labeling contract before classifying evidence. A missing landing alone never attributes the ending to an external merge. Recording, closure and archive require no final-review currency. |
| AC amendment | `ApplyAmendment`: current proposal, source hash, stage and `LinkedStoryWorkstream` under one write reservation; existing runner guard stays authoritative. The proposal itself is inserted by `PostAmendmentProposal` under `reqs.WithStory`, which rechecks in the insert's transaction that the `requirements_conflict` source is still pending, the story is still linked to the conflict's workstream, its content is unlocked or implementing, and its criteria still hash to the proposal's base; a resolved source writes nothing; drift writes nothing and returns the fallback marker, so the workflow resumes guidance-only, as `ApplyAmendment` does, and then closes the source superseded with the ruling kept; unlinked or locked closes the source superseded with no resume, where `ApplyAmendment` instead fails closed with `ErrStoryOwnership` and leaves its proposal pending. Unlinked and locked each record a declined `ac_amendment` `operation_result` on the workstream and story; a posted proposal, and a guidance-only resume (drift included) once the run has resumed, record a succeeded one, which retires an earlier decline. The insert holds no story ownership, and the runner guard stays an apply-time deferral. |
| Operator cancel of a planner call (`cancel`, `abandon`) | `reqs.CancelStoryContent` in one `reqs.WithStory` write, reached by `POST /stories/{id}/cancel` (`cancelPlannerCall`, `server/internal/api/mutations_cancel.go`) only after `closePlannerRun`, through `closeAdmittedRunExecution`, confirmed the run closed, having cancelled the described run only while the story is still in the admitted entry and, once acquired, held by that run and the run holding the story closed Canceled (or none holds it). It refuses, writing nothing, unless the story is still in the stage, the cancelled execution still owns it, no REQS apply of that execution entered its write interval (`content_applying`, or its write record entered) and the story records its pre-entry state, entered at the entry the cancel was admitted for (`ClaimOrigin.EnteredAt`), so evidence read for one entry never restores a later one. A queued cancel closes the planning run through the same admission, bound to the queued handoff it admitted, and its `abandon` binds to that entry; a story planning acquired for that entry meanwhile is cancelled as a drafting one, and one it finished, or a later entry, stands. Otherwise it takes `abandon` (a first draft, entered from `queued`) or `cancel` to the recorded status (`draft`, `draft_failed`, `approved` or `pending` for an `editing` story) through `fsm.TransitionStory`, writes the record's data and its title, type and target_repo columns through `SaveStoryContent` in the same `reqs.WithStory` write (deliberately not `MutateStoryContent`, which derives those columns from the data's mirrors and would overwrite them from a legacy row's stale ones), and for an edit returns to `pending` the clarifications that edit's dispatch superseded (`RestoreEditSupersededClarifications`, matching the run ID `UpdatePendingClarificationSupersededByEdit` stamped; the cancel holds, from before its admission through the restore, the project lifecycle lock the edit route holds from reading those rows through stamping them after its dispatch); `story_changed` is recorded in the transaction and published after commit, then each restored clarification's `clarification_changed`. A refusal is reported with the status the story reached. |
| Planner REQS apply | `ApplyPlanningAnnotationsDetailed` checks the execution under `reqslock`; `content_applying` links its Git interval to the FSM CAS. `runGit` passes the lock descriptor to children; stage exit uses a nonblocking lock acquisition to prove their writes ended. Success completion (`pm.finishStory`) waits for surviving holders before its transaction, with plain reads and up to `pm.RequirementsLockWait`; a free lock clears only its own owner's marker under the reacquired lock (`reqs.SettleContentApplying`), and a lock still held at the bound keeps ownership and the marker and records the lock-held diagnostic on the story; a lock that cannot be checked stops the wait at once, and the story keeps its ownership and marker and records the lock's acquire error. |
| Planner sequencing turn | After a non-Arc refine reply parses, is not a refusal and passes the drafting checks -- its drafted `depends_on`'s own `storydeps.PlannedLinks`/`Validate` check included, whose refusal still redrafts -- `pm.RunRefineAttempt` runs one more agent call in the drafting session: `pm.runPlannerAgent` with stage `pm_refine` and the drafting result's `SessionID`, so it runs as `pm_refine_resume` through `agents.RunStageWithOptions` and sends the rendered sequencing prompt (`pm.buildSequencingPrompt`, `prompts/sequence_story.md`) itself via `plannerAgentInvocation.ResumePrompt`; every resume -- first round or feedback -- sends that prompt itself, which asks only for the sequencing answer and carries any feedback rendered into it (never `planner_retry_resume`'s full-story ask), and a session the run cannot carry falls back cold once onto the same prompt (`FullPrompt`). The answer is read by `pm.parseSequencingAnswer` and combined by `pm.combineSequencing`: the story's list plus each answered story it does not already name, each with its reason, checked only by `storydeps.Validate` (`story.depends_on.invalid`). An agent failure classifies through `pm.plannerAgentOutcome` exactly like a drafting one; an unreadable answer or a Validate refusal returns the diagnostics with the session and the carried draft (`AttemptResult.PendingOutput`, with the drafting call's capture as `PendingCaptureID`), so the next attempt skips the drafting turn and revises only the answer against the existing `pm.MaxPlannerAttempts` allowance. On success `output.DeferredDependencies` is the combined list's waiting flag, settled before the deferred-dependency decision and the REQS annotation; `output.Story.DependsOn` stays as drafted and the answer rides the output (`PlannerOutput.SequencingAnswer`) to `pm.finishStory`, whose landing combines the two again through `combineSequencing` under the writer reservation, writes the result, and appends each added prerequisite's id and full one-line reason to the `story_changed` reason it records on every destination -- an empty answer leaves that landing unchanged. A deferred result's landing stores no `reqs_scope` (`pm.landedReqsScope`), while its output keeps the reply's. A landing whose re-validation refuses the combined list (`story.depends_on.invalid`: a prerequisite the answer added gained a dependency on the story since the attempt checked it, say) lands nothing and returns `pm.LandingDependencyRefusal`; the finalize activity reports it as its result, not an error (`LandingResult.DependencyRefusal`, through `landingResult`), and the section body hands the outcome back to `runPlannerLoop` (`plannerCarry`): the next attempt of the same allowance revises only the answer in the result's session, fed the refusal, and a spent allowance ends as validation exhaustion naming it. Every other landing error fails the leg as before, and so does the refusal in a history recorded before the hand-back shipped (`planner-landing-refusal`), whose leg is asked for no such result. Every carried round checks the drafted list again before the turn, so a refusal of an entry the draft itself names redrafts instead. The carried loop keeps the refused loop's attempt logs and write-interval evidence, so a cancel does not win after its REQS write. Both agent calls share the attempt activity's one start-to-close window, two `pm_refine` stage timeouts plus the buffer convention (`doubleShotStartToClose` over `StageTimeoutSeconds["pm_refine"]`, no new setting). |
| Planner edit sequencing turn | After a non-Arc edit reply parses, is not a refusal and passes `refuseUnplaceableScope` -- and only for a story whose entry record (`reqs.ClaimOriginOf` on the story row, never the pre-transition begin snapshot the prompt showed) names `draft`, `draft_failed`, `approved` or `pending` -- `pm.RunEditAttempt` runs one more agent call in the editing session: `pm.runPlannerAgent` with stage `pm_edit` and the edit result's `SessionID`, so it runs as `pm_edit_resume` sending the rendered sequencing prompt itself via `plannerAgentInvocation.ResumePrompt` (the refine turn's contract; a session the run cannot carry falls back cold once onto the same prompt). Its base list is the story's stored list (`storydeps.PlannedLinks` with a nil planned list); the answer is read by `pm.parseSequencingAnswer` and checked by `pm.combineSequencing`, and an unreadable or refused one carries the edit output into a round that revises only the answer (`AttemptResult.PendingOutput`/`PendingCaptureID`/`PendingAgent`, threaded through `EditAttemptInput.PendingAgent`). The turn runs before `reqs.ApplyPlanningAnnotationsDetailed`, so a failed turn leaves REQS untouched; agent edits at Arc review keep their existing returns and run no turn. A combined list with an unfinished prerequisite sets `output.DeferredDependencies` and returns success before the annotation, as a waiting draft does, so the edit neither claims nor collides with a prerequisite's WIP region. The answer rides the output (`PlannerOutput.SequencingAnswer`, a pointer so no-turn and the answer "none" stay distinct across the activity boundary) to the landing: `pm.finishStory` combines the stored list read under the writer reservation with the answered entries through `combineSequencing`, as the drafting landing does, writes `UpdateStoryDependencies` and the `data["depends_on"]` mirror, lands the story `pending` through the internal `edit_complete` editing-to-pending transition when a prerequisite is unfinished or the attempt deferred its annotation (the dependency handoff releases and replans it), else where it lands today, and appends each added prerequisite's id and full one-line reason to the `story_changed` reason. A landing that refuses the combined list hands the edit back to its planner loop exactly as a refused draft is (`pm.LandingDependencyRefusal`, `plannerCarry`); `pm.RunEditFinalizeSuccess` returns the refusal without saving the feedback, which the edit still carries. Both agent calls share the attempt activity's one start-to-close window, two `pm_edit` stage timeouts plus the buffer convention (`doubleShotStartToClose` over `StageTimeoutSeconds["pm_edit"]`, no new setting). |
| Planner suggestion release/completion | `TransitionSuggestionWithData` checks the current association, expected story stage and planning-start marker inside its transaction. |
| Planner deferred work | `pm.finishStory`'s planning leg writes the reply's `deferred` list through `reqs.SaveDeferredSuggestions` in the result's own `MutateStoryContent` transaction, after the same ownership check: planner-origin suggestions waiting for the story, replacing only that story's `available` planner suggestions. Their `suggestion_changed` events are recorded in the transaction and published after commit. |
| Bookkeeping | Flow-run and completion stamps use `MutateStoryContent`; independently stored answers/events do not replace story content. |
| Browser classification | `browser.Classify` saves the first successful Boolean via `MutateStoryContent`, checking the story's project, stage and workstream association after the model call. Planning uses the same writer through `ClassifyPlanning`, checking its existing `content_owner` execution claim instead of a workstream association. Later stages read the saved decision without replacing content. No writer reservation spans the model call. |
| Story creation | `allocateStoryNumbers` (`server/internal/api/mutations_plan.go`) is the only source of story numbers, and its callers are the only story-row writers: `createBuiltStory` (`/plan/new`, `/plan/quick`, suggestion claims), `createCopiedStory` (clone) and `applyPlanSplitProposalTx` (split and Arc breakdown children). Each allocates and inserts in one transaction through `InsertStory`; story rows are deleted only through `DeleteStory`. Numbering rules: **Story numbers** below. |
| Archive story completion | `markStoryImplemented` reserves the story through self-heal, completion, timestamp and event persistence, through `MutateStoryContentStamped`. `finalizeStory` records the merge transcript only after that transaction succeeds. |

Limits: these are ownership checks, not story version history or stale-client-screen negotiation. Snapshot comparison is conservative and can refuse after bookkeeping changes. Existing artifact serialization remains: split marker publication retains its current transaction/REQS behavior, and the amendment's bounded liveness guard can hold the SQLite writer during its probe. Legacy split proposals without an input anchor require a new proposal through the existing split action. Legacy in-flight planning inputs without a handoff marker and planner results without a matching owner are refused; deploying this change alongside old workers that still write unconditionally is not supported. No compatibility claim is made that a new worker can fence an old binary's SQL.

Split admission (`splitRefusal`, `dispatchPlanSplitFlow`, `RunPlanSplit`) and
`applyPlanSplitProposalTx` share `reqs.CheckArcBreakdown`: an arc-type source
is refused (`story.split.arc`), writing nothing; only the Arc proposal
operation, whose source is not yet an Arc, plans an Arc's children. The apply
check runs inside the write transaction, including when the source became an
Arc after the proposal was generated. Splitting an ordinary Arc child remains
available and keeps the resulting stories in the same Arc.

Connector planning input must pass through `attachments.Prepare` under the existing content owner. Never attach a mutable cache path or fabricate identity or a trusted digest by rereading old cache bytes. Extend the existing provider writes and owned capture boundary; do not add per-client attachment policy.

Story content writers MUST use `reqs.WithStory` / `MutateStoryContent` / `TransitionStoryContent` and identify their owning FSM stage or transition. Planner results must validate the acquiring execution as well as the stage. Extend this shared contract and its existing tests; do not add local locks or separate eligibility-check/unconditional-write pairs. Keep the ownership lifetimes in WF.md and the writer inventory in docs/ARCHITECTURE.md synchronized. Never hold a database transaction across an agent call; cancellation and permission to persist are separate. Planner artifact writes must carry `CommitReqsOptions.ContentOwner` through the existing REQS apply boundary; never bypass its write-interval marker or discard the lock descriptor inherited by Git.

### Story numbers

Every story has one number: the one its id carries. The grammar is
`storytype.ParseNumber`'s -- a known type prefix (`STORY`, `BUG`, `ARC`), one
dash, then only ASCII digits naming a positive int64, leading zeros allowed
(`STORY-007` is 7). The database applies the same function: the db package
registers it on its connections as `story_number(id)`, and the stories triggers
and the 000082 backfill call it, so SQL has no grammar of its own. A
connection without it (the `sqlite3` shell) cannot write a story row.

- **Stored and immutable.** `stories.number` holds the number. The
  `stories_number_bi` trigger refuses an id that carries none and a supplied
  number other than the id's. The unique index `idx_stories_project_number`
  refuses a second story with the same number in a project, whatever its type
  or zero padding (`STORY-0007`, `BUG-0007`, `STORY-007`). `stories_number_bu`
  refuses a write to `id` or `number` that would change the number. A
  same-value write such as `ReserveStoryWrite`'s `SET id = id` passes. Retyping
  keeps both id and number.
- **One mark per project.** `story_number_marks.high_water` is the highest
  number ever inserted in the project, shared by every type. `stories_number_ai`
  raises it in the inserting transaction, so a rolled-back insert leaves it
  where it was; no delete lowers it. `allocateStoryNumbers` takes the writer
  reservation on the mark, then hands out mark+1 onward.
- **No reissue.** An insert at or below the mark is refused, naming the id and
  the mark. That covers an explicit id and the number of a deleted story,
  including after every story is deleted or the database is reopened. The
  guarantee holds while the database stays on 000082 or later; a downgrade
  ends it (below).
- **Upgrade.** Migration 000082 backfills each number from its id and seeds
  each mark from the highest surviving story. Numbers deleted before it cannot
  be reconstructed. It applies only through the explicit migration run, `hashd
  internal migrate-dbs` or `hashd restart` on the server host
  (`db.MigrateProjectDir`), never on an ordinary `db.Open`. Before golang-migrate
  marks 000082, the run refuses a database holding a story id that carries no
  number, or two in a project sharing one: nothing changes, the diagnostic lists
  every such id, and hashd renumbers nothing; once they are resolved, rerun
  `hashd internal migrate-dbs` (or `hashd restart`). 000082's down migration
  restores the previous stories schema with every row and drops the marks, so
  it carries no numbering guarantee: the older release numbers from its
  surviving stories and can reissue a deleted number itself, and a later
  re-upgrade seeds each mark from the surviving stories again. A number deleted
  before the downgrade, whether before or after the first upgrade, can then be
  issued again.

### Story workstream ownership

An ordinary story has no workstream before its claim and exactly one
implementation workstream after it. The workstream is the story's execution
detail, not a sibling of it. An Arc never executes and owns none; each Arc
child is an ordinary story under the same rule. Lineage an earlier attempt
left behind after its row was deleted (commits, events, intent captures) is
attributed history of the single implementation, not a second one. A closed
workstream kept after close or abandon keeps its story link while
`stories.workstream_id` is cleared: it is the story's single ended
implementation, and still owns the story; reopening the abandoned story
restores `stories.workstream_id` via `LockStoryToWorkstream` in the reopen
transaction. Temporal executions are unaffected;
workflow IDs and their singletons stay as they are.

Enforcement:

- **Claim.** The story run inserts the workstream and links it in one
  transaction. `LockStoryToWorkstream` refuses to link a story whose other
  workstream row still exists, and the handler maps a refused insert on the
  index below to the same `run.story.lock` 409, naming the workstream that
  already claims the story; a primary-key id collision keeps
  `run.story.orphaned_artifacts`.
- **Storage.** The unique index `idx_workstreams_project_story` admits one
  workstream per `(project, story_number)`, terminal rows included: the
  linked story's number within its project, so every alias of a story,
  before and after a retype, is one owner (migration 000083 keyed it on
  `story_id`; 000199 moved it to the number). A link with no number is
  unlinked; text that named no story keeps its own uniqueness
  (`idx_workstreams_project_story_text`) and owns no story.
- **Upgrade.** Before golang-migrate marks 000083, the migration run refuses a
  database where two workstreams of a project share a `story_id`: nothing
  changes, the diagnostic (`db.migrate.story_workstreams`) lists every project,
  story and workstream, and hashd chooses no winner and deletes, merges or
  relinks nothing; once they are resolved, rerun `hashd internal migrate-dbs`
  (or `hashd restart`). Links that break the rule without blocking the index --
  a dangling link either way, a forward link the workstream does not return, a
  live (not closed or merged) workstream naming a story whose forward link is
  empty, a row whose project disagrees with the project directory or with its
  linked row -- are logged one WARN line each (`db.migrate.story_workstream_links`)
  and left in place. 000083's down migration drops only the index and keeps
  every row. Before 000199 the run likewise refuses a project whose
  workstream links resolve to one story number through different texts
  (`STORY-0005` beside `BUG-0005`), listing each number and workstream
  (`db.migrate.workstream_story_numbers`).
- **Archive.** The archive finishes a story only through its sole workstream
  linked both ways, the reverse link read by the story's number within its
  project; any other shape is refused (`merge.archive.story_link`)
  before the story's requirements are burned or it is marked implemented.

Direction, in stages:

1. **Enforce ownership** (this change): the claim, the index, the upgrade
   refusal and the archive refusal above.
2. **Consolidate** story and execution reads and operator commands behind the
   existing compatibility surfaces (future).
3. **Retire** redundant workstream persistence and identity, only after a
   separately reviewed migration (future).

## Agent Attempts

Sign-in failures capture the invocation's selected owner, registered runner and
provider account before probes or completion callbacks can change the login.
The provider identity comes only from the agent's declared `login_identity`
reader in that owner's home or selected registration; unreadable or unavailable
identity is unknown, never the hashd owner's email. The existing runner credential
reply carries the public identity separately from the secret, so a proxy launch
keeps it without receiving the proxy credential. Recovery preserves the selected
API-key, push, proxy or machine-local method; no client bootstrap is implied.
Credential-read infrastructure errors remain errors, not completed attempts.
Stage adapters retain the typed Diagnostic in `DiagnosticFailureData` and failed
stage details. Standing reads use those details when the event is outside the
history window, with the same condition identity and retirement rules. The
cycle's shared finish boundary propagates persistence/notification failures;
a version marker preserves historical replay, and the parent avoids a second
closure. Add-commit retryability follows the returned error, not the presence
of a Diagnostic in the planner's reply.

Agent context rejections are classified in `agents.ClassifyAgentResult` for all
configured agents, using shared provider error forms. The retry reader consumes
that decision; clients do not classify the output. Structured error evidence is separated from ordinary transcript prose;
Claude status routing retains precedence. A context-specific 400/413 body
uses `context_exhausted`; authentication, usage limits and upstream failures
retain their existing recovery. No prompt content is trimmed to make it fit.

`runflow.RunImplementStage` persists HEAD, the checked-out ref and microcommit ID
in the private `implementation_checkpoint` row before each agent launch. It is
the only pending Git baseline, independent of sessions, runs and the story fork
point. Preflight reconciles it before selection/gate re-entry; activity retries
do so before constructing Git context. `restoreImplementCommits` accepts only a
linear unpublished advance on that ref and soft-resets it to the captured HEAD,
preserving the index and working files. The checkpoint clears only after this
succeeds, including recovery from interruption between soft reset and DB clear.
Failed writes stop progression. Failure/fallback, clarification, `already_done`,
artifact guards, tests and review then use their ordinary paths. An authorized
reset/replan clears the checkpoint after its Git reset succeeds; a replan
clears it with the rest of the retired attempt's records
(`runflow.DiscardAttemptRecords`). Partial breakdown never clears the checkpoint. Explicit workstream deletion removes it with its owner.

Full `hashd reset` and `hashd replan` also retire the merge-gate repair at
`mergeflow.MergeGateRecoveryKey(ws)`: the story's record, including one owned
by an earlier workstream, or the existing workstream fallback when unlinked.
`finishWorkstreamReset` calls `retireMergeGateRepairIn` in a transaction after
the successful Git reset and guarded plan write. The whole row is archived in
one `merge_gate_repair_retired` timeline entry with operation `reset`, atomically
with its deletion; the returned publisher runs only after commit. Earlier
refusals and failures keep the record, and absence on retry produces no entry.
The next gate resolves current repo commands and a new failure can claim one
automatic FIX. Pin enforcement still applies while a command remains unpaid.
`finishWorkstreamReplan` uses the same retirement transaction immediately
after its guarded skeleton write or guarded plan clear, with operation
`replan`. Both CAS refusal paths preserve the complete repair. Every retiring
verb always writes the complete row into its own receipt; bounded excerpts in
earlier blocked events cannot replace it.
`discardRetiredAttempt` / `runflow.DiscardAttemptRecords` remain binding-only:
requirements approval and the run's own breakdown keep the commands, failure
evidence and spent allowance while detaching the FIX. Replan owns its full
retirement separately. `reject --reset` and close retain their existing behavior. Answering a breakdown
refusal with `proceed` also keeps binding-only disposal, including when it reuses
replan preparation to replace the plan.
Changed, skipped, absent or unparseable configuration cannot drop unpaid
checks. A qualifying workstream verification or exact revision-bound acceptance pays
each command independently of the retained row; a later failure renews only its
command without renewing the allowance. Pin notices explain discharge and name
reset, checkpoint reset and replan as whole-record retirement boundaries.

Replan and its partial form are one route and one handler:

| Action | Endpoint | Route class | Command |
|---|---|---|---|
| Full replan | `POST /workstreams/{id}/replan` (`feedback`) | `trigger:replan` | `hashd replan [id] [-f ..]` |
| Partial replan | `POST /workstreams/{id}/replan` (`from_commit`, `feedback`) | `trigger:replan` | `hashd replan <ws> --from-commit <COMMIT-ID>`, TUI `N` dialog and the Web replan dialog |

A standing PLAN_DEFECT gate ([WF: The PLAN_DEFECT gate](../WF.md#the-plan_defect-gate-re-plan-or-retry))
offers only two actions, on the existing routes:

| Action | Endpoint | Route class | Command |
|---|---|---|---|
| Re-plan from the rewind commit | `POST /workstreams/{id}/replan` (`from_commit` = `plan_defect_gate.rewind_commit`, `feedback`) | `trigger:replan` | `hashd replan <ws> --from-commit <rewind commit>` |
| Replan, at a convergence stop (`replan_convergence.stop` set) | `POST /workstreams/{id}/replan` (`feedback`, `from_commit` the operator chooses) | `trigger:replan` | `hashd replan <ws>` or `hashd replan <ws> --from-commit <COMMIT-ID>` |
| Judge is wrong – retry with guidance | `POST /workstreams/{id}/reject` (`feedback`) | `trigger:reject` | `hashd reject <ws> -f "<guidance>"` |

`withWorkstreamActionLabels` names the two rows from the served gate
(`planDefectGate`): the replan row names the rewind commit, says when that is
a full replan, and under a limitation says the operator chooses the commit,
with the limitation as its note. Approve, skip, edit_commit, add_commit and
feedback (`reqs.PlanDefectWithheld`) are withheld in `WorkstreamOperatorActions`
with `reqs.PlanDefectGateReason`, and their routes refuse them with a 409
(`verdict_gate.plan_defect`) through `planDefectVerbRefusal`: approve in
`requireApproveAvailable`, the others before their own work. Skip, edit_commit,
add_commit and feedback refuse again inside their write transaction, where
`reqs.ResolveParkedVerdictGate` / `ResolveParkedVerdictGateWithPlan` find the
parked record. One predicate, `reqs.ParkedPlanDefect`, decides rows and
refusals. `hashd story add-commit` fires `add_commit` and takes its
destination from the contract, the row's guards evaluated at the write:
`ready_to_merge`, `merge_test_failed` and `merge_conflicts` return the workstream
to `active` with the append. At `merge_conflicts` the runner first confirms
the conflicted attempt is abandoned and aborts a leftover rebase of the
workstream's own branch. When the attempt cannot be abandoned, add-commit is
refused before the planner runs and nothing changes. From `active`,
`implementing` and `awaiting_human_review` it stays. Add-commit is not offered
at `pr_open` or `pr_approved`; work is added to a PR-state workstream with
`hashd reject`.

The same read serves `replan_convergence` (`replanConvergence`, read with the
gate in `planDefectGate`) on `GET /workstreams/{id}` and the snapshot: every
approved replan oldest first, and as `stop` the convergence stop the standing
record lands as, decided by `runflow.ReplanConvergence.PlanDefectStopCode`,
the derivation `runflow.HeldVerdictGate` lands it with. It is present exactly
when the workstream has reached its limit of approved replans or a
not-converged stop stands. At a convergence stop the replan row is the
ordinary "Replan" with no rewind note, reject keeps "Judge is wrong – retry
with guidance", the withheld rows and `planDefectRefusal` carry a reason that
proposes no re-plan from the rewind commit, and the answer refusal's next
steps (`verdictGateNextSteps`) are the landed stop's
(`runflow.PlanDefectNextSteps` under its code).

Both run `replanWorkstreamLocked` -> `prepareWorkstreamReplan` ->
`FinishWorkstreamReplan`, close before reset, then leave the full replan's
regeneration to the operator's next `hashd run` ([WF: Plan regeneration](../WF.md#plan-regeneration-reset--replan--reject)).
The replan verb's own replan (`byVerb`, the route) also returns the story to
`draft` in the approved-replan record's transaction (`returnStoryToPlanning`,
admitted first by `storyPlanningAdmission`), and once its locks are released
hands `-f` to the planner (`replanFeedbackToPlanner` -> `editStory`). While
the story stands in a state in which no workstream may run -- any but
`implementing` and the three terminal states --
the workstream is held (`laneHoldingStory`, `laneHoldRefusal`, applied by
`RequireLaneAction` and `withLaneHoldAvailability`), and the accepted story's workstream run starts
it (`startAcceptedLaneStory`), rewriting the plan's story-derived head from the
accepted story first (`plan.WithStory`). Only an open workstream counts: a story whose
workstream was closed is replaced and provisioned as before.
That run's breakdown also plans a partial replan's workstream after its kept
commits (`runflow.RunBreakdownPreStage` -> `regenerateReplanTail`, stored by
`runflow.StorePartialReplanPlan`, which takes an empty tail as planning
nothing). A breakdown on a workstream broken down before numbers from the
`breakdown_ids` runner read (`nextPlannedCommitNumber`, over every planned
`microcommits` row), refuses a lower-numbered commit
(`stage.breakdown.numbering_restarted`), includes the minimal-implementation
section when the worktree differs from its fork point
(`laneHasUnmergedCode`, through `mergeflow.EffectiveBaseForWorkstream`), and
stops a full replan's empty answer blocked (`BreakdownOutcome.NoChanges`); in
autonomous mode the cycle then closes the workstream (`closeNoChanges` ->
`Server.CloseLaneWithNoChanges`, built from the close's `commitWorkstreamClose`,
`closeStoryInTx`, `finishAbandonment` and `afterStoryClosed`). A
replan whose input carries the judge's verdict keeps the earlier breakdown
(`regenerateJudgedReplanTail` on the partial leg, no numbering on the full).
A full breakdown checks its generated IDs with `plan.RepeatedCommitID` before
the plan write (`d.Breakdown.Plan`), because `reqs.refuseDuplicateCommitIDs`
refusing there reaches the workflow as a records-access failure. A repeat
returns the `BreakdownOutcome` failure built from a Diagnostic
(`stage.breakdown.duplicate_commit`, `failure.RunRetry` next step) through
`runflow.DiagnosticFailureData`, the same branch as an agent Diagnostic; the
cycle records and publishes it through the outcome-evidence failure path
(`breakdownControl`, `outcomeFailureEvidence`). The rerun is the `run` row of
`available_actions`, with no failure-specific rule.
`from_commit` must be selectable (`plan.ReplanSelectable`: a done commit or
the first not done), checked before the close and again on the re-read row
after it; there is no preview token, since replan runs only on a stopped workstream
(`no_active_work`). The `replan` edges leave `active`, `implementing`,
`awaiting_human_review`, `ready_to_merge`, `final_review_with_concerns` and an
idle `pr_open` or `pr_approved`, all to `active` behind `worktree_exists` and
`no_active_work`; the story's own `replan` edges go from `implementing` and
`approved` to `draft` behind `story_has_a_workstream`; at a PR stage the same
reset publishes to the existing PR branch under its observed lease, and the
CLI, TUI and Web offer the verb from the server's `replan` row alone.
A partial replan rewinds through `ResetWorktreeToBase`
with the boundary, writes `plan.UnmarkFrom` through the same plan CAS instead
of the story skeleton, and in one transaction records the boundary in
`workstreams.replan_from_commit` and runs `runflow.DiscardRewoundRecords`
with the boundary and every later plan id: reviews and commit failures of the
kept commits stay, those of the discarded commits and every final review go,
and transcripts are never deleted. Full replan, which clears
`replan_from_commit` as reset does, and the other `DiscardAttemptRecords`
callers are unchanged.

On the command side the partial form shows what it asks the server to discard:
`hashd replan <ws> --from-commit` reads the workstream's snapshot first, lists the kept
micro-commits (every one before the boundary) and the discarded ones (the
boundary and every later), and asks at a terminal prompt before sending;
without a terminal it refuses unless `--yes` is passed, naming the exact `-y`
command, which keeps an explicit `--server` selection. The retries a server
refusal of either replan form names (`failure.ReplanRetry`, a full replan's
backup-cleanup re-run included) get that selection too: the server cannot know
it, so the client rebuilds each exact retry from its own request and pins each
whole occurrence, never reading the feedback or boundary inside it as a
command; a last help line names the server for what stays whole, a raw POST
or another command. The full form reads the same snapshot through the same
base. While the snapshot carries `replan_convergence` (a replan limit holds),
both forms print the convergence warning -- what has not converged, with no
count, and every approved replan oldest first in `hashd show`'s words
(`writeApprovedReplans`) -- the partial form above its kept and discarded
lists, compared with them on the re-read after a terminal confirmation, and
the full form then confirms by the same convention, re-reading after a
terminal confirmation to hold the workstream it confirmed: `-y` proceeds,
a terminal asks with no default (Enter alone asks again), and without either
it sends nothing and refuses (`replan.confirmation`) naming the exact `-y` command
(`failure.WorkstreamReplanConfirmed`, or its `--feedback` form with the
feedback as typed), which keeps an explicit `--server`. Without
`replan_convergence` the full form sends without asking. The request body
carries no confirmation, so a raw REST replan runs as before, and a confirmed
replan past a limit runs and is recorded like any other. The lists, the
warning, the prompt and the request all address the workstream the snapshot
returned rather than the reference as typed, so a story whose implementation
link moves while the confirmation waits cannot redirect the discard. A returned ID in a story form
(a legacy `176` implementing STORY-0178) is the exception, since every
`/workstreams/{id}` route reads it as another story's reference: such a
workstream is addressed by its own story's ID (`storyref.WorkstreamRef`), the
reference the server's replan retries name it by too, a first-commit retry's
POST and the read it names included. The re-read after a terminal
confirmation refuses (`workstream.resolve.identity_changed`), sending nothing,
once that story reaches another workstream, and the server rewinds only from a
boundary listed in the plan of the workstream the request reaches.

Another control on the workstream page opens the Web replan dialog on a commit
of its own by dispatching the window event `ws-replan-from` with the commit's ID
as its detail (`wsReplanVerb`); a commit the plan does not hold opens the dialog
on its default rewind point, saying so.

Checkpoint reset uses `recordDiscard` and the existing runner `ResetDiscard`
evidence path before rewinding. Its `reset_discard` origins are the complete
reachability difference `checkpoint HEAD..CheckpointBackup.Original`, including
merged history. The runner reuses `resetWorktreeCalls`; it never accesses the DB.
The server fences each write and admits only the assigned checkpoint target,
project, repository, story and workstream. Full resets retain their independent
fork-point verification. A checkpoint retry uses the backup's original tip and
reuses the matching workstream-scoped transformation, preserving its origins
and completion state. Recording failure prevents rewind; completion requires an
observed rewind, and withdrawal requires HEAD provably unchanged. Failures after
rewind retain the discard, checkpoint and backup. An unresolved stamp is not
inferred from a retry already at target. Receipt-backed cleanup does no discard
writes and never rewinds.

`hashd reject --reset` retires the same story recovery record in
`retireResetCheckpoint`, after comparing the assigned checkpoint to the current
one. It reads the current workstream through the transaction queries and calls
`retireMergeGateRepairIn` with operation `reject --reset`. Repair deletion,
its complete `merge_gate_repair_retired` receipt, checkpoint deletion and the
existing `checkpoint_reset` backup receipt share the stage's fenced `stageWrite`
transaction. `commitrecord.RetireCheckpointDiscardIntentsIn` uses the same
transaction to move only completed intents of the pending micro-commit to
`did_not_survive`, following proven rewrite links from their resolved SHA to
dropped origins of the confirmed `reset_discard` for the backup's original tip
and checkpoint target, including a successful rebase followed by failed
publication. The scoped query walks backwards from that transformation's dropped
origins over earlier proven links; direct matches remain included, and
investigative evidence is never followed. Project,
repository, workstream and branch must match. This completed-intent transition
preserves SHA, expected/actual trees, candidate evidence, attribution,
replacement links and historical commit rows; open-intent settlement is unchanged.
An unstamped required discard explicitly refuses the receipt transaction,
retaining its original record, completed intents, checkpoint and backup without
a success receipt or receipt-backed cleanup. A retry already at checkpoint HEAD
does not confirm the original rewind; a newly observed rewind is required.
A changed checkpoint writes nothing; failure to write either receipt rolls
everything back, including intent retirement. An unpublished FIX then restarts
through fresh implementation, ordinary verification and commit completion,
without adopting the discarded SHA or reporting its rewrite gap. Earlier
completed micro-commits, plan completion and review guidance remain; recovery
authority and rewrite observation are unchanged. At a review park the same `stageWrite`
transaction also transitions `reset` from `awaiting_human_review` to `active`;
the route closes only `run:{project}:{ws}` before dispatching the stage, and
refuses every other open execution. Both publishers run only after commit. No repair
means only the checkpoint receipt is written. The backup receipt's format stays
unchanged: `cleanupCompletedCheckpointReset` still selects only `checkpoint_reset`
events, and a cleanup-only retry neither resets Git again nor retires a subsequent
repair or subsequent intents. Backup cleanup remains after the committed receipt.

Unchanged HEAD needs no remote access. Recovery checks advertised refs at every
distinct configured fetch/push destination, batching missing object IDs into
one ordinary fetch per destination. It preserves refs, configuration and
FETCH_HEAD, disables incidental maintenance/submodule recursion, and uses the
existing `git.network_timeout` and process-group cancellation. Stdin needs no
temporary file. Fetched historical file contents can occupy shared object
storage even after failure: the timeout is not a size cap, and recovery does not
run GC or delete objects another worktree may need. Shallow or unavailable
ancestry refuses recovery. The guarantee covers advertised snapshots, not past
publication through hidden/deleted refs or unconfigured destinations, nor an
atomic exclusion against a concurrent push.

## Discovery Failure Records

Discovery save failures carry the existing `Diagnostic` from suggestion
validation through the workflow into `discovery_failed.data.diagnostic`.
`data.error` remains a short status summary. The emitter records before
publishing, and its notification and `/plan/status` share a project-scoped
`hashd show-prompt ev_N` link to the existing full-event reader. Complete
suggestion titles, dependency explanations and recovery help stay in that event;
the existing event adapter also exposes them as its typed `diagnostic` field.
The bus's existing ShortStr limit applies only to the notification. Failed
recording propagates as a workflow failure. Rejected batches preserve the prior
suggestions; operators rerun discovery, while batch API callers may correct and
resubmit their input. No second diagnostic store or discovery lifecycle is added.

## Externally Closed Runs

An execution the engine terminates, or closes at an engine-level time limit,
runs no workflow exit code, so its run gets no closing outcome from the run
workflow. The housekeeping sweep's external-closure reconciliation pass
(`reconcileExternallyClosedRuns`, `server/internal/api/run_close_reconcile.go`)
runs before the substage-timeout failsafe and closes such a run with
`run_closed_externally` only on the engine's conclusive account of the
execution chain its `run_started` row recorded. It is timeline-only: it changes
no workstream state, claim, run row or recovery behavior, and an inconclusive
evaluation records nothing and waits for the next sweep. The engine janitor's
CLOSED pass (`sweepFamilyClosed`, `server/internal/api/dispatch_engine.go`)
runs the same evaluation over a still-existing workstream's candidate runs
before it deletes that workstream's `run:` histories, and skips those deletes
for the pass when any evaluation is inconclusive, so evidence is not deleted
before it is read. The evidence rule and its fail-alive cases are in
[WF](../WF.md#run-close); the janitor's part is under its engine-state janitor.

## Source Ownership

- `server/`: Go server, CLI, state, Temporal workflows, and agent execution.
- `web/`: Go web client.
- `packages/`: Python client library, TUI, Telegram bot, and connectors.
- `prompts/`, `schemas/`: agent instructions and output contracts.
- `dist/`, `scripts/`: packaging and build tooling.

Regenerate downstream contracts with `cd server && task generate`; never edit
generated files. Authored sources include SQL, Go types, and Python msgspec types.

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

Project directives live in `projects/<project>/directives.md` under the
operations root (never the project's repository) and are supplied by the
server to every runner; workstream directives are stored with
the workstream. Operator clients obtain state through the server.
Keep runtime data out of source control; runtime directories are gitignored.

## Canonical Parsers

Plan parsing and plan markdown mutation are Go-canonical in
`server/internal/plan`. Python consumers use the REST compatibility shim.

Duration parsing is Go-canonical in `server/internal/duration`. Python
consumers use the REST compatibility shim.

Plan parsing and plan markdown mutation are Go-canonical in `server/internal/plan` (Python's `hashd_client.planparse` calls `POST /plan/parse`, pinned by `tests/fixtures/plan/plan_samples.json`); duration parsing is Go-canonical in `server/internal/duration` (pinned by `tests/fixtures/duration/samples.json`). Never add parsing regexes or mutation logic elsewhere; extend the Go package and its fixture, and expose it over REST if a client needs it.

## Source Checkpoints

`sourcecheckpoint.Save` owns the existing `skip --discard` patch backup.
It preserves staged and unstaged source separately, including binary and
non-ignored untracked files, without changing the story branch. A private
artifact directory holds `index.patch`, `worktree.patch`, a versioned
`manifest.json` with the exact HEAD, reconstructed tree IDs and SHA-256
digests, and (when commits need transferring) `base.bundle`.

The workstream's recorded provisioning `base_sha` is an explicit prerequisite
only if Git confirms it is an ancestor of HEAD. The bundle carries HEAD's
history excluding that base; when HEAD equals the base, no bundle is needed.
No rebase-base receipt is currently stored. A missing or non-ancestor record
therefore falls back to full ancestry, with the reason in the manifest.
Remote-tracking refs are never used to guess what a receiver has.

Capture proves both patch layers against the quiescent source, verifies the
bundle, and syncs files and directory entries before returning. Existing skip
ownership and active-agent guards remain in force; capture failure prevents
discard. `sourcecheckpoint.Verify` checks digests, Git prerequisites and both
reconstructed trees in a private scratch repository, without changing the
destination's refs, index or files. Missing prerequisites and corrupt artifacts
fail explicitly. After verification, restoring elsewhere requires importing
the bundle, checking out the manifest's HEAD, and applying the two patch layers
in order; the existing printed restore command remains for the original
worktree at HEAD.

This is a source artifact contract, not a handoff or FSM acceptance endpoint.
Callers own quiescence, artifact provenance and immutable retention. It carries
no harness state, ignored untracked files or submodule contents; changed
filtered files and dirty submodules are refused. Force-added tracked files
remain source. Backup retention stays with the existing run directory, and
no checkpoint branch or ref is pushed to the forge.

## Runner Registry

`/runners` and `hashd runner add/list/show/remove` manage execution identities.
Additional remote runners are a Team feature; Solo has one local runner.
Server startup alone provisions the stable `local` identity and replaces its
private, memory-held credential. The public create route cannot select local
identity. Local and remote credentials use the same scoped authentication and
`POST /runner/check-in` handler, including on loopback.

The system/auth database owns `runners` and `runner_grants`. They are not runs,
holds, agent credentials or project databases. A personal runner belongs to its
registering user. An administrator can register a team runner. Only the owner or
an administrator may remove a personal runner; team removal requires an
administrator. Reads show one's personal runners, team runners and the local
runner; administrators can inspect all. User removal revokes owned runners in
the same transaction as other credential revocations.

Every remote runner has exactly one effective access level, which says whose
project's work it takes. Nothing stores the level; it is derived from the
runner's ownership and its `runner_grants` rows (`runnerAccessOf`):

- **Private**: a personal runner (`hashd runner add <name>`, `--access private`,
  or `--owner <email>` for an active user; naming another owner requires a
  server administrator). It runs only its owner's work, from any project, and
  registration writes no grant rows for it. Any existing grant rows never scope
  it and never admit another owner's work.
- **Anyone**: a shared runner (`--access anyone`, administrator only) with no
  grant rows. It runs any project's work.
- **These projects**: a shared runner with grant rows (`--project`, repeatable,
  administrator only). It runs only the work of exactly the distinct projects
  those rows name.

Registration writes each grant row with both execute and gating evidence, so
for a shared runner the project set and its execute grants are the same thing.
The two stay separate stored permissions: a remote runner's result gates the
work its level admits unless a grant row covering that work withholds gating
evidence. Fleet sign-in offers as login owners the active users whose work the
level could run: any user for Anyone, a user who can view at least one of its
projects for These projects, and only its owner for Private.
Work for project P with recorded owner O is eligible on a runner when O is set,
O can view P under the existing project access (`CanViewProject`: open
visibility, listed users and teams, owner and admin roles), and the level admits
it: Anyone any P, These projects a P in its set, Private only when O is the
runner's owner. Being the runner's owner or a server administrator never widens
the level, and runner access never grants project access. Placement
(`admitPlacementDestination`) and every runner-side execution check
(`authorizeRunnerAssignment`) apply the same rule and answer one refusal
diagnostic (`runnerRefused`), which names the runner, its level and the work's
project, never the runner's other projects, and who can change the runner's
access: the private owner, or for a shared runner a server administrator.
Access changes govern new placements only. An execution check whose
assignment continues its work's current stored placement (`continuesPlacement`:
the placement has not been fenced by a `--no-drain` runner access change for
that runner and epoch, the workstream is placed on this remote runner at the
assignment's own placement epoch and still belongs to the assignment's owner,
and the work was not closed since that placement was made, the latest placement
change) skips the level alone, so queued and running work, and its
resumed, retried and recovered successors on that placement, finish on the
runner after a draining access change. Everything else still applies to it: O's
access to P, the runner credential, an active runner owner, Team for a remote
runner, the gating-evidence permission and the occurrence fences. A live stage
that merges the work finishes its own stage calls and result, and the archive
after it and the recovery of either continue there: merged work is never closed
or left. Another workstream, closed work reopened on the same placement, an
obsolete epoch (a move away, back again included) and epoch-zero legacy work
continue nothing, and a destination is admitted by the level as before.
Runner reads (`runnerInfo`: `/runners`, registration and join-link replies,
`/network`, and doctor as one line per runner) serve each remote runner's `access`: the level, the
private owner, and the These projects set the reader can view, with
`projects_withheld` set when some are hidden and never their names or count.
The level is derived before that filtering, so a runner whose projects are
all hidden still reads as These projects.

Changing a remote runner's access goes through `PATCH /runners/{id}/access`
(`hashd runner access <runner> [--access anyone|private] [--project P]... [--owner EMAIL] [--no-drain]`),
which takes `RunnerAccessChangeBody` (embedding `RunnerAccessSelection` plus
optional `no_drain`) where an empty selection is refused (422) rather than
defaulting to Private. It is
Team-only (`RemoteRunnerTeamRequired`), refuses the local runner and revoked
runners (409), and looks up the runner through `ReadRunner(ctx, id, false)` so
visibility and fuzzy not-found match runner reads. Authorization checks the
current row: a Private runner may be changed only by its owner (even a server
administrator who is not the owner is refused, naming the owner's display
name), and a shared runner requires a server administrator
(`RequireServerAdministratorFor`, naming server administrators: owner or admin
role). A Private owner may convert their runner to Anyone or These projects
without administrator approval; keeping a Private runner Private preserves its
owner and refuses any attempt to name another owner (no transfer). Converting a
shared runner to Private takes an active owner, defaulting to the actor.
Inside one `db.New(s.AuthDB).Write` transaction under `LockRunnerAccessChange`,
the handler re-reads the runner and its grants, validates the result, updates
`ownership` and `owner_user_id` (`UpdateRunnerAccess`), and replaces its grant
rows (`DeleteRunnerGrants` + `InsertRunnerGrant`): These projects retains any
already-granted project's `execute` and `gating_evidence` values (carried onto
a `grantee=team` row when previously Private) and grants new projects
`execute=1, gating_evidence=1`; Anyone and Private end with no grants. The
whole change is refused, naming the project(s), whenever a dropped grant has
`gating_evidence=0` on a project that either the resulting level admits (Anyone
admits every project; Private admits every project of its owner) or still has
non-closed work placed on this runner, because dropping it would let work still
reaching the runner start gating (`AdmitRunnerResult`). Any refusal leaves the
stored configuration untouched, identifies and stops nothing, and unrelated
runners are never modified.
Placed work drains by default: the handler never touches assignments,
placements or epochs (existing placements finish via `continuesPlacement` in
`AuthorizeRunnerAssignment`, while new placements follow `runnerExecutes`).
With `no_drain`, inside the same AuthDB write transaction under
`LockRunnerAccessChange`, the handler scans every non-closed placed workstream
on the runner (`ListPlacedWorkstreamsByRunner` via `Pool.GetReadOnly`) against
`runnerExecutes` on the updated row and grants, and records one AuthDB
`runner_access_placement_fenced` event per refused placement (keyed by
`project` and `workstream_id`, carrying `runner_id` and `placement_epoch`).
`continuesPlacement` reads that fence through the start transaction's `q` and
returns false for that runner and epoch, ending continuation once the change
commits without needing anything from the runner; a Move bumps the epoch and
clears the fence. In the same transaction, `RecordRunnerAccessChange`
(`Emitter.RecordRunnerAccessChanged`) records `runner_changed`
(`change: "access_changed"`, `actor_user_id`, `placed_work: "stopped"` when any
placed work was stopped and `"drained"` otherwise) on the updated row so
recipients follow the resulting ownership, published only after commit. After commit, outside any transaction, each stopped workstream receives a
durable `run_failed` Diagnostic built from `runnerRefused`
(`failure.RunnerScopeRefused`, naming the acting user and offering
`failure.StoryRunnerMove`, tagged with the fenced `runner_id` and
`placement_epoch`, without inserting a synthetic `runs` row) and
`DispatchRunnerAccessStop` starts `RunnerAccessStopWorkflow`
(`runneraccessstop:{runner}:{stop}`) to cancel every deterministic
runner-owning workflow family still bound to each fenced placement
(`CancelFencedDispatchedWork`, bypassing hold admission while preserving
standing holds, serialized with placement moves via ctx-aware per-workstream
`lockWorkstreamPlacementStop` acquired outside
`LockProjectLifecycle` so a resumed waiting run on a moved destination is never
cancelled and a stalled cancel never blocks unrelated project mutations, while
still superseding or kill-stopping any live non-departed runner assignments
bound to the fenced `(runner_id, placement_epoch)` even after Move advances
placement). Reporting and stop-workflow dispatch run detached from request
cancellation and independently of that remote cancellation fanout, preserves the historical stop and owner alert even if Move raced ahead
(retiring its current-error presentation once placement advances), and
propagates any project DB write or stop-dispatch failure explicitly via
`RunnerAccessStopDeliveryError` instead of reporting complete success. The
story and its work remain intact, and `runnerChoices` serves the
fenced-placement refusal on the current runner even if access is later restored
while the epoch stays fenced.
The reply returns `RunnerAccessChangeReply` (`RunnerInfo` with `SetRunnerSlots`
plus the complete, uncapped `stopped_work` list).

`GET /network` (`networkStatus`, `server/internal/api/network.go`) advertises
runner management capabilities through `fsm.ActionAvailability`, using its
optional `choices` field for the selections the caller is authorized to pick.
The choices and availability predicates live beside the resolver in
`server/internal/api/runner_access.go` (`runnerRegistrationChoicesFor`,
`runnerAccessChangeChoicesFor`, `canChangeRunnerAccessFor`,
`RunnerHasMutableAccess`, `runnerAccessChangeAllowsOtherOwner`) so `GET /network`
and the mutation handlers share one authorization decision:

| Action | Availability row (`GET /network`) | Choices | Endpoint | Offered when |
|---|---|---|---|---|
| Register a remote runner | `add_runner` ("Add a runner") on `available_actions` | `private` (signed-in member); `anyone`, `projects`, `private`, `owner` (server administrator) | `POST /runners` | Team mode, network access enabled with at least one address, signed-in user |
| Change a runner's access | `change_runner_access` ("Change access") on `runners[].available_actions` | `anyone`, `projects`, `private` (Private owner); `anyone`, `projects`, `private`, `owner` (server administrator on a shared remote runner); `anyone`, `projects` (server administrator on the local runner) | `PATCH /runners/{id}/access` | Team mode, unrevoked runner, authorized access manager (owner for Private, server administrator for shared and local); withheld for revoked runners and another user's Private runner. Only `revoke_runner` is withheld for the local runner |
| Revoke a remote runner | `revoke_runner` ("Revoke") on `runners[].available_actions` | — | `DELETE /runners/{id}` | Unrevoked remote runner; Private owner or any server administrator |

The
local runner (`ownership = server`) uses the same Anyone / These projects
access model, defaults to Anyone (no grant rows) and is never Private. No claim in a check-in can grant permission.

`GET /runners` and `GET /runners/{id}` also serve each runner's scheduling
facts beside its placed count (`setRunnerSlots`,
`server/internal/api/runners/runner_observations.go`): `capacity`,
`active_load` and `queue`, read from the store that governs dispatch
(`runnerslots.Store.List`), so the queue is in the order `ClaimNext` admits it
and no client recomputes it. Each entry carries its project, workstream id,
story label, `tier`, `stage_group` (`fsm.RunnerQueueStageGroup.String`),
`micro_commits_done`, `micro_commits_total` and `waiting_since`. Each listed
entry's label is read for its own story (`notify.ReadStoryLabels`), from the
story id the ordering read already carried (`runnerslots.QueueEntry.StoryID`),
never as one IN list over the queue, which has no bound. The queue is
served whole, with no truncation or count cap, except that collection reads
omit hidden projects: an entry of a project the reader cannot view
(`CanViewProject`) is left out and `queue_withheld` is set, never with the
project's name or the entries' count, while `active_load` counts every
project, as admission does, and can exceed `capacity` by each project's merge
lock holder admitted via `runnerslots.Store.AdmitMergeLockHolder` plus that
project's landed merges preparing their archive before queueing for the lock
again, served as it is without clamping; a merge lock holder is never in
`queue`. A read that fails serves `slots_error` in place of
all three, never a partial queue, and the runner's other facts still read.
The read spans every project on the runner, so its failure can name a hidden
one (`runnerslots.WorkstreamReadError`): every response that carries a slot
read's failure takes it through `RunnerSlotsError`, which tells a reader who
cannot view that project only that a workstream of a project it cannot view
could not be read, and logs the failure whole. The runner reads apply it
themselves; the workstream reads and verbs get it from
`runnerSlotWaitingReason` -- the overlay, the run row and Go
(`slotQueuedReason`), `ResumeReleasePendingRun` and the inflight inventory --
and a release's outcomes apply it to their dispatch pass and queue read.
`runner_queue_changed`, which names the runner, is the refresh trigger; an
entry's place moving because another entry progressed publishes nothing more.

Creation issues a revocable credential once. Record creation and credential
issuance are separate internal operations, committed atomically with initial
grants and a lifecycle event. Only its SHA-256 hash is stored, using the existing
identity/token and TLS-pairing implementation. Reads and events expose neither
the credential nor its hash. Removal revokes access and retains provenance.
A lost creation response is not recoverable as plaintext. Issue a fresh link
with `hashd runner join-link <id-or-name>` (see “Rejoining an existing runner”).
This keeps the runner ID, grants and placements. Remove the registration only
when the runner itself is unwanted.

A runner principal has only its server-resolved ID and credential identity; it
never becomes an operator or agent principal. Its admitted routes are the
private runner endpoints (check-in, event stream, assignments, artifacts and
responses), which explicitly refuse ordinary operator tokens and tokenless Solo
callers. Revocation and owner removal are checked again in
the check-in write. Solo also refuses an existing remote credential after a
deployment-mode change.

Version, OS, architecture, capabilities and last contact are observations, not
proof of capability or an online/offline inference. The server reports exact
version compatibility; no stale-contact timeout is invented. Registry changes
and check-ins record `runner_changed` in the system events store and publish
after commit; personal notifications use the existing recipient filter.

Public administration and private runner calls remain separate API authorities.

The local runner is a child process, `hashd internal runner-local`, which
hashd-server starts through the `localrunner` supervisor. It reaches
the server only through the runner check-in and event-stream routes, with the
local credential, as a remote runner does. The credential arrives once on stdin.
Of the server's environment it inherits only the names every hashd child
inherits, never the store key or a forge credential. Like any runner it keeps
its journal, agent homes, clones and checkouts under its own root, its
`HASHD_OPS_ROOT`: `<ops>-runner`, beside the server's ops dir and never in it
(`runnerlayout.LocalRunnerRoot`), so no checkout's ancestor lies inside the
closed ops dir. It starts unfenced and carries the server's own fence
(`Fence.WrapRunner`), so the server's ops dir stays closed to every command it
starts through a fence, beside that command's own; the runner process and what
it starts without a fence are not kept out of it. The
server shares that root's agent-homes store for its own agents. The M029
upgrade first moves an ops root that is, or is inside, a project checkout to
`~/.hashd` (only hashd's own entries; the checkout keeps its files), so no
stage works from a directory whose ancestors include the checkout. The M030
upgrade moved storage kept under the ops dir by earlier releases; until it has
run, the server does not start its local runner. Neither upgrade is stopped by
a command occurrence no workflow can consume any more (its root workflow is not
running): once their refusals for live work (an open run workflow, an offered,
started or answered runner assignment) have passed, they close it and record
one `command_closed` timeline row per workstream naming the stage, which
re-runs on the next `hashd run`. Housekeeping closes the same
leftovers at runtime, only once Temporal reports the root workflow's latest run
closed or no execution of it; a describe that fails or times out leaves the
occurrence open for the next sweep. A runner's stage preparation drops, from
a checkout it reuses, each stale Python virtualenv at its top: a directory
holding `pyvenv.cfg` whose `bin/activate` names another place, as one moved
with its checkout (M029/M030) does, since its console scripts exec the
interpreter by the path it was created at. One holding a file the checkout
tracks or does not ignore is kept and logged. `uv run` recreates a dropped
one. It runs in its
own process group and, on Linux, dies with the server (Pdeathsig). Its output
and its exit are server log lines, and its failure is never the server's. There
is no restart policy: a child that exits starts again with the server, and each
exit says so. On shutdown the server asks it to stop and does not wait.
Local and remote runners use the same connection loop and reconnect schedule:
a dropped stream or transient check-in failure reconnects within the running
process; credential, release, identity or trust refusal stops it.

Before each check-in the runner settles what its stage journal still holds
unsettled (`runnerconnect/stage_journal.go`). For each such attempt it reads
the assignment's state, `GET /runner/assignments/{id}/state`
(`types.RunnerAssignmentState`: phase, receipts and execution identity), never
the assignment's input, which can be megabytes. An attempt the server closed
(`superseded` or `closed_unknown`) with no start receipt on either side and no
retained exclusion never ran here: it is dropped, with any cleanup record it
holds, and is not read again. An attempt that did start and whose holder ended
before recording a cleanup is settled by a reboot proof
(`rebooted_and_excluded`), or on the same boot by a restart proof
(`restarted_and_killed`): a later process of the same runner, on the same ops
root, kills the attempt owner's systemd user scope units, whose identity the
attempt's custody recorded at start, finds its exclusions free, and reports
it. A process death alone does not prove its workspace is free, so an attempt
whose launches ran without scopes, or whose custody lacks platform identity,
still waits for its stage deadline or a reboot proof. A whole stage outside a Run (a merge outside a Run, a planning section or the acceptance-criteria amendment derivation) that its own process stopped without a result because of a connection or session loss, or any whole stage stopped because the runner is shutting down, has its joined cleanup marked `ConnectionLost` and is reported while still open on the same boot; a Run's stage keeps running through a connection loss, and any other result-less ending (an artifact-size, publish or binding failure) is not reported.

### Running a registered runner

`hashd runner add <name> --project <project>` prints a one-time connect link
containing the server URL and the connect grant. Server CA trust is stored separately. The link
expires one hour after registration and is single use. On the runner machine,
set `HASHD_OPS_ROOT` to an absolute directory owned by the runner process:

```sh
hashd runner connect '<link>'
# On shared machines, keep the grant out of argv and shell history:
hashd runner connect - < runner-link
hashd runner start
```

Connect exchanges the grant at `POST /auth/session` over the trusted TLS connection
and saves the runner profile privately (0600). The exchange atomically replaces
the purpose-separated grant hash with the existing runner credential hash; it
adds no table, changes no project grant and issues no operator authority. A
connect grant cannot authenticate a runner request. Revocation and inactive
owners also refuse exchange. The profile is read by `runner start` and by
`agents login` on that machine. Sign agents in on each runner:

```sh
hashd agents login claude --server https://harpe:7433
```

The saved connection is the runner's only credential: with none saved,
`runner start` refuses with a Diagnostic naming `hashd runner connect`. A
`--server` flag, `HASHD_SERVER_URL` or the cached server configuration that
selects a server other than the paired one is refused before anything starts.
The one-time connect link is the approved exception to the no-credential-in-argv rule; prefer `runner connect -` on shared machines. Session credentials are never command-line arguments or
environment variables. System roots and the saved hashd CA authenticate the server.

`hashd runner start` starts the runner in the background and returns, naming
its output file. It spawns `hashd runner start --foreground` through the same
pidfile machinery as `hashd start` (`spawnBackground`), with `HASHD_OPS_ROOT`
set to the absolute runner storage; the pidfile and output are
`<ops>/runner/runner.pid` and `<ops>/runner/runner.log`. That storage outlives a
reboot, so the pidfile also records the runner's start time and the boot it was
written in (`run.Options.RecordStart`; the boot ID `run.HolderDefunct` compares,
from the kernel on Linux and WSL2 and the boot session UUID on macOS). A record
from another boot, one whose start cannot be verified, or a pid another process
holds later reads as no runner (`run.PIDFileTarget`), so start starts one and
stop signals nothing. The server's pidfiles in its runtime directory stay bare
PIDs and are read as before. Run again while that runner is running, it says so and starts
nothing. `hashd runner stop` stops it
by its pidfile (`stopByPID`) and succeeds when none is running. Like `hashd
start` and `hashd stop`, these act on this machine only and do not go through
REST. `hashd runner start --foreground` runs the runner attached to the
terminal, with its output on standard output and standard error; anything that
itself keeps the runner running (a service manager, a container's start
command, a process manager) runs that form. The foreground
process uses the same connection, journal, dispatcher and managed stage runtime
as the server's local runner; it reconnects using the connection's existing
schedule. SIGINT or SIGTERM stops it. A refused credential or incompatible release stops with a Diagnostic.
`hashd runner service install` registers the runner with this machine's user
service manager, running `hashd runner start --foreground` with the absolute
binary, runner storage, the validated server (`HASHD_SERVER_URL`) and the
invoking shell's `PATH`, its output appended to
`<ops>/runner/runner.log`; `hashd runner service uninstall` removes it. On
Linux and WSL2 that is the systemd user unit `hashd-runner` with lingering; on
macOS it is the launchd agent `hashd-runner` in `~/Library/LaunchAgents`, which
runs while its user is logged in, and stopping it boots it out. The
install, lingering, administrator-step and remove pieces live in
`server/internal/usersvc`, which takes a service description and knows nothing
of the runner. Its preflight refuses, before anything is written, what needs an
administrator or a machine setting, with the step as a Diagnostic; a failure
after the unit is written removes it again. With the unit installed, `hashd
runner start` and `hashd runner stop` start and stop the service instead of a
pidfile process. These too act on this machine only and do not go through REST.
The local server continues to supervise its own local runner as before.

### What a runner holds

Under its root a runner keeps a clone per person, project and repository
(`repos/<key>`), a checkout per story (`worktrees/<repo-key>/<workspace>`) and,
in its state directory, each story's workspace state, operation and run
directories (`workspaces/`) and retained consoles (`retained-logs/`). The keys
are hashes, so each item gets a note where it is created
(`runnerworkspace.Note`): beside a per-story item (`<item>.note`), naming its
project and story, and inside a clone's Git directory, naming its project and
origin. Notes are written atomically; an item with no readable note is never
deleted. Items made before notes existed are noted once from the bindings of
the runner's started assignments (`noteHeldItems`).

The runner owns the open stories placed on it and the stories whose archive is
unfinished, and deletes what it holds of any other. On each connection, once
its event stream opens, a per-connection worker (`ownershipExchange`) names
every story its notes name in the check-in's `holds`. The server
(`RunnerOwnership`, `server/internal/api/runner_ownership.go`) answers each,
project by project under `TryLockProjectLifecycle`: `owned`, `not_owned` with
the exact bindings of the runner's copies (from its started assignments of the
story), whether it `moved` (still open, placed on another runner) or is
finished (closed, abandoned, gone, or its project gone) and, for a closed
story, whether the close kept its branch (`workstreams.close_keep_branch`,
recorded by `commitWorkstreamClose`; a close recorded before it reads as
kept), or `unknown` -- a held lifecycle lock, a workstream with a live
execution, or any failed read -- which keeps the items. A project whose
directory is confirmed absent owns nothing. For a `not_owned` story the runner
takes every checkout exclusion without waiting (one held leaves the whole
story for the next pass), stops and joins the story's attempts its journal
records, and removes, forced and with each clone's lock taken for one removal
at a time, each checkout under its exact binding
(`runnerworkspace.HoldDeparture`, `runflow.RunTeardownWorktree`), then its
branch once no checkout has it, unless kept (`dropManagedDeparture`). A moved
story keeps everything else: its workspace state, operation and run
directories, retained consoles and scratch checkouts, with their notes. A
finished story's departure also fences the story in the dispatcher, so no
attempt of it launches until the departure ends, and removes the archive and
docs update scratch checkouts its operation records name, in whichever clone
they lie (`Host.HoldClone`), then the story's records by their notes. What it could not delete, and the changes a removal
discarded, are kept on disk (`runner_cleanup_reports.json`) until a check-in's
`cleanup_reports` delivers them: the server records a report naming a readable
story on that story, naming the reporting runner, when that runner is the
story's current runner or started a stage of it, and any other as a problem
of the runner (`runner_journal_problem`, scope `cleanup`); a failed read of
those records or a failed write fails the check-in, so the runner sends them
again. This exchange replaces the returning runner's stand-down notices.

The same check-in names every clone by the project and origin its note
records, and every project with a code-map index folder
(`cbm.Projects.IndexedProjects`), whose index names the runner reads before
the check-in. A project exists unless its database is confirmed absent; a
failure to open or read it answers `unknown`. A clone's source exists while
the project's root (a single-repository project's has no repository row; a
several-repository project's is its primary), its document store, or any
repository row names it, a row only marked not used included: the server's
own address names a repository by name, and a forge origin is compared with
each repository's origin read now (`repositorySourcePolicy`); a failed read
answers `unknown`. The runner removes a clone of a gone source under the
clone's lock taken without waiting, only when `git worktree list` on the clone
shows no checkout registered in it, and never removes the lock file
(`dropManagedClone`). For an existing project the answer gives the index names
still active on the runner (`ListActiveCBMProjectNamesOnRunner`) and the
runner deletes the others through the claim-checked delete; a gone project's
folder is removed in turn with indexing and deletion, unless a checkout claims
one of its indexes (`cbm.Projects.RemoveProject`). Failures to list, read or
remove a clone or index are cleanup reports, recorded as problems of the
runner. The server's own code-map janitor no longer reaches runners.

The check-in also names every conversation whose delivered files the runner
keeps, by the project and conversation (session id and delivery key) noted
beside its directory under the chat records (`managedHeldConversations`); a
directory with no readable note is never named, and so never removed. A
conversation is `owned` while its project's chat session with that id has
that delivery key (`conversationOwnership`), `not_owned` when the session is
gone, has another key, or its project's database is confirmed absent, and
`unknown` as a story is. The runner removes a `not_owned` conversation's
directory, then its note (`dropGoneConversations`); what it cannot remove is
a cleanup report (`runner.ownership.chat`). A turn marks its conversation's
directory running before it writes the note (`beginConversationTurn`), and a
removal answered while a turn of it runs waits for that turn's end, so a
delivery never recreates a directory whose note is gone. Every turn, once it
ends, asks for another exchange (`askOwnership`), since the delete's own
exchange may have run before the turn noted its copies -- while the call was
being prepared, or after the server stopped waiting for a withdrawn call --
and a removal deferred to its end may have failed; that exchange lists the
noted directory, removes it and reports a removal that fails again. The ask
goes to the runner's current connection, so a turn a reconnect left running
asks the new one, or comes before its first exchange.

The exchange runs again on a connected runner when its event stream sends an
`ownership` frame (`types.RunnerOwnershipFrame`), and never on an assignments
frame: every check-in, the exchange's own included, publishes `runner_changed`,
so an exchange per snapshot would set off the next one without end. The frame
is the stream's rendering of the publish-only `runner_ownership_changed`
(`Emitter.PublishRunnerOwnershipChanged`), published only once the change is
complete: `announceOwnershipChanged` holds it until the project lifecycle lock
is released, for the runner a story moved off (`moveStoryPlacement`), for a
closed or abandoned story's runner (`commitWorkstreamClose`, and the story
close for a story with no workstream), and for every connected runner once a
project's database is removed, a repository row is deleted or pruned
(marking a repository not used announces nothing), or a conversation is
deleted (`deleteChatSessionCascade`). A merge or run execution, either of
which may archive the story, and any execution an exchange answered `unknown`
for, announce once it has closed (`announceOwnershipAfterRun`, the Arc
proposal close observer's wait). The verb never waits for the runner and
nothing is retried; a runner that misses the frame gets a fresh answer when
it connects.

## Runner Architecture: Decided Direction

**Design decided 2026-10-20; shipped. This is the current execution
topology.** The registry, assignment/evidence stores and receipt consumer are
the live machinery: implementation, test, review, merge gate, and PR work
(along with workstream provisioning, breakdown, commit, rebase, conflict
resolution, docs updates, story refinement including its repository
routing with `pm_route`, story editing with `pm_edit`, story splitting
and Arc proposals with `plan_split`, a draft descope's criterion return with
`pm_criterion_return`, and acceptance-criteria amendment
derivation with `ac_amendment_derive`) execute in a separate local or remote
runner process,
through the same execution code and API boundary, while the server retains
workflow authority. The server still hosts these stages in-process:
discovery (`pm_discovery`, `tech_tree`), build-system detection
(`detect`), and project description and tech-stack suggestions
(`pm_describe`). Interactive chat (`chat`) runs each turn on a runner as a
story-less agent stage call (**Chat context and evidence**). Solo has one local runner; remote runners are a Team feature. A
same-UID local runner is a code boundary, **not a security boundary**. See
[docs/REMOTE.md](REMOTE.md#runner-guide) for what hashd does when a runner
drops out or comes back, and how to connect one.

Fresh refinement, story edits, split proposals, Arc proposals and criterion
returns use the existing whole-stage offer, start and receipt lifecycle with a
story-content claim and placement (`pm_route`, `pm_refine`, `pm_edit`,
`plan_split`, `pm_criterion_return`; a split takes placement only, its
currency being the split source hash, an Arc proposal attempt's `plan_split`
is fenced by its operation's execution when its input is prepared and when its
answer is stored, and a criterion return takes placement only too, fenced by
the story's preparation mark and by the read its begin leg identified when its
input is prepared and when its answer is applied). The runner prepares
detached source views and runs the routing agent, browser classifier (for
refinement) and the drafting/editing, sequencing, split-proposal, Arc
proposal and criterion-return turns. The server validates and applies the
answer with the PM and requirements holders. A criterion return's server read
ships the REQS text it read (`RunnerCriterionReturnInput.ReqsContent`, as a
split ships `RunnerPlanSplitInput.ReqsContent`); the runner writes it as its
own file, runs the planner loop (`pm.PrepareCriterionReturn`, up to
`pm.MaxPlannerAttempts` calls with retry feedback, launched with `pm_edit`'s
settings and recorded under `pm_criterion_return`) and hands back the reply
with that text (`pm.CriterionReturnAnswer`); the server's apply leg confirms
the text is the one it read and checks the reply again against it before any
REQS-lock recheck or write.
A runner loss cancels the exact planning execution -- a refine, an edit, a
split, an Arc proposal attempt or a draft's criterion return, found by its
workflow ID and matched by its root input's placement; a split and a criterion
return are each probed on their own, whatever the story's status -- and
records a retryable story failure when cancellation wins: a split's failed
`plan_split` outcome, the Arc attempt's failure
(`reqs.RecordArcProposalFailure`), or a failed `criterion_return` outcome
naming the runner, written with the clearing of that execution's preparing
mark (`workflows.RecordCriterionReturn`, `stopPlacedCriterionReturn`), so the
criterion stays live and descoping it again prepares from scratch. A
criterion return holds no REQS lock across its agent call, so the cancel
releases only the PM section; its single-shot apply leg, once scheduled, runs
to its end and the run closes on its result. It cancels a placed workstream's
acceptance-criteria amendment derivation the same way, found by its pending
requirements-conflict clarification's workflow ID and matched by its root
input's placement (`stopPlacedAmendmentDerive`); when cancellation wins -- the
`ac_amendment_derive` stage was pending, so nothing was written, and the run
closed Canceled or failed on the cancel's own command fence before the cancel
reached it (`workflows.DeriveRefusedByFence`) -- the server
resumes the ruling as guidance with a note naming the runner, closes the
clarification superseded with that note and records a declined `ac_amendment`
outcome (`workflows.ResumeAmendmentGuidanceOnly`). A decide, post or resume leg
already scheduled runs to its end, and the run then closes on its result. With
its runner gone, the stage's stop settles on closing its occurrence, as a
planning assignment's does, since the deriver can only produce an answer.

### Authority, placement and checkpoints

Only the server transitions story/workstream state, through Temporal and the
FSM. Runners report facts. A recovery checkpoint is a real pushed commit whose
remote SHA the server confirms before accepting it with the corresponding FSM
transition. Push and database acceptance are not one transaction: recovery must
reconcile a pushed but unaccepted commit against its recorded attempt. Source
recovery does not undo external effects; existing idempotency and reconciliation
rules still apply.

Placement records one routing fact: `(work kind, work ID) -> (runner ID, epoch)`.
A story's runner assignment (`stories.runner_id`, `stories.placement_epoch`) is set at epoch 1 in the insert that creates the story — chosen for the story's own owner from the connected, compatible runners admitting the project's work with the lowest cross-project unfinished-workstream load ratio, re-admitted under `holdRunnerAccessForPlacement` around the creating write — and kept through close, reopen and workstream replacement unless explicitly moved, and its workstream reads that assignment through `workstream_read`; chat,
planning and other work without a workstream also need placement. Jobs, requests
and results carry the epoch. An explicit move increments it, fences old-holder
acceptance and restarts from the last pushed checkpoint. The current
placement is also the work's authority to continue on its runner when that
runner's access no longer admits it (**Runner Registry**): only an assignment
under the current epoch continues, and only a move is admitted by access. The server retains
accepted SHAs, lineage, verdicts and evidence, not a replica of runner paths,
PIDs, indexes or live worktree state.

A story read's `placement` is the story's own assignment, served for closed and workstream-less stories too. The single-story read (`GET /stories/{id}`) serves `runner_choices` for a
started, unfinished story when a runner besides the one its work is on is
eligible to run it: each unrevoked runner whose access admits the project's
work for the story's recorded owner (runnerExecutes, which the local runner
follows like any runner; remote runners only in Team), with the move's own refusal of it when it is not usable now (the
destination admission the move applies), and a refusal of the choices as
a whole (the caller is not the story's owner, or the choices could not be
read). The runner the work is on is listed first even when its access would
refuse a new placement; it then carries that refusal, explaining that the work
continues on its existing placement, and the choices are served for it even
when no other runner is eligible. The TUI story detail (`p`) and the Web story head (`runner…`) offer only
a runner the server admits, send the one move (`POST /stories/{id}/runner`)
decided on the served placement, show a `placement.confirm_discard`
refusal whole and confirm it by sending the same move with `confirm_discard`,
and then re-read the story. Whether the story is at a stage boundary is decided
only by the move, which refuses `placement.stage_open` whole. A stage is open
on the old runner while that runner's listing holds an attempt of the
workstream; settlement is history and never refuses a move. While the story's
current runner has not yet reported an earlier started attempt, the move is
refused with a Diagnostic that names that runner, says it reports the attempt
on its next check-in once it is running, and names no command. Exception: a
move from an offline, unfenced runner is held by neither an attempt that
runner's listing holds without a result nor its missing report, before or
after the stage's deadline: the placement change raises the epoch past the
attempt, so the runner's listing stops holding it and a result it sends is
refused as fenced. Such a move accepts its own ordinary run when
its open commands match that exact placement and execution, when that
execution has acknowledged a boundary between stages, or when it holds no
open command. The move
checks the published branch as it does for connected moves and asks for
confirmation before discarding known unpublished work. It ends the exact run
under its command cancellation fence, closes its command cursors in the
placement transaction and retires its checkpoint, session and run context.
On return the old runner uses the committed departure and original assignment
to drop that placement under the workspace and repository holds. If this
runner has a recorded start receipt at a higher epoch for the workstream,
the server withholds the cleanup notice and leaves the older files in place.
The runner keeps its journal, retained results and consoles.
Nothing is sent to the absent runner. Go starts new work on the destination
from what was published or from the recorded base. A published merge gate
keeps its decision and a stopped merge uses the usual explicit Merge path.
A separate exception applies when
leaving a placement fenced by a `--no-drain` runner access change
(`runnerAccessPlacementFenced`, shared with `AuthorizeRunnerAssignment` and
`continuesPlacement`, which enforce the fence on that runner and epoch even if
access is later restored until Move advances the epoch), the move
skips the open command-cursor check and live-attempt
check even if the left runner is offline or never acknowledged the stop, closes
any leftover open command cursors for that workstream in the same move write
transaction through `commandcursor.ListLeftoversForWorkstream`,
`commandcursor.CloseLeftover` and `RecordLeftoversClosed`
(`LeftoverPlacementFenced`), still enforces every other move refusal (finished,
`rebasing`, kept rebase landing, published-branch requirement, destination
admission, saved human edits and `placement.changed`), retires the stopped
Diagnostic via `placementErrorBoundary`, and runs the existing left-runner
cleanup (including its unreachable-runner warning). A story whose workstream is `rebasing`, its rebase running or stopped, is refused `placement.rebase_unpublished` whole instead, judged on the workstream row under the move's write lock together with the open-stage check: until the rebase lands, the rebased branch exists only in the checkout on its current runner, so the person publishes or cancels the rebase first. A confirmed move to the runner the story is already on is refused the same way, and this refusal takes precedence over `placement.stage_open`. A story not at `rebasing` whose base-moved rebase resolution is kept on its current placement is refused `placement.confirm_discard` on an unconfirmed move to another runner, judged under the same write lock right after the `rebasing` check: the resolution exists only in that runner's checkout, so "Rebase again" (`hashd rebase <story> -y`) keeps it while a confirmed move to another runner discards the kept resolution, retires its landing record in the same write transaction, never as a publication, and records a `story_rebase` `discarded` (`operation_discarded`) notice in that transaction (published after commit) that replaces the base-moved stop and names the full resolved commit and the runner it was on, so a later `hashd rebase` starts fresh from the destination's checkout. An unconfirmed move to the runner the story is already on stays a no-op; a confirmed move to that same runner is refused `placement.rebase_same_runner` under the same write lock and changes nothing (no placement event, no rebuild, landing record untouched), because moving to the runner the story is already on rebuilds nothing and cannot discard the resolution there.

The runner owns its clone and worktrees and pushes each real micro-commit with
an explicit expected-SHA `--force-with-lease`. This will be on by default, with
one project opt-out for repositories whose CI builds every branch; the setting
name is not yet exposed. Work branches therefore appear before their PR.
Hashd neither waits for nor reads customer CI on these pre-PR pushes: its own
test stage and merge gate decide. With pushes disabled, local progress remains
distinct from the last pushed recovery point; moving work can redo unpushed
commits. An intact runner resumes its own branch against server commit records.

There are no WIP commits of uncommitted implement/test/review work, hidden
checkpoint refs or server-side checkpoint bundles in this target. Failure before
a checkpoint abandons that attempt; server recovery uses existing retry rules.
The source-checkpoint facilities described above are separate from
the runner recovery contract. A Git lease protects a ref from an
unexpected overwrite; it is not an epoch fence or proof of FSM acceptance.

### Interrupted resolve undo

The existing resolve workflow restores interrupted work only with its exact
execution claim and original runner placement. After taking the workspace lock,
the runner checks the live sequencer's canonical hashd capture steps, detached
HEAD, branch and original commit before aborting. The transition back to
`merge_conflicts` and token-bound claim release commit together; an unconfirmed
restore keeps the claim. An abandoned response can repeat confirmed finalization.

An ended-run backstop requires an affirmative exact-run Temporal closure.
Supervised and gatekeeper AI Resolve performs undo then the ordinary resolve;
autonomous housekeeping performs undo only. Both require the original runner
connected and compatible. `UndoOnly` is Temporal input only: stage payloads are
explicitly projected into the unchanged runner input. Authorization binds the
existing opaque assignment identity to its claim; transfer and finalization
bindings stay in the server's existing command-cursor preparation column.

Resolve starts carry a claim fingerprint in Temporal's `resolve_execution_claim`
memo only. After a lost start reply, preparation or a later recovery check can
fill the missing run ID only from an exact memo match and an unchanged claim,
branch and placement. Missing or mismatched evidence leaves ownership held.
The memo never enters runner payloads or client interfaces.

### Execution ownership

| Work | Runner | Server |
|---|---|---|
| Provision, setup, detection | Clone/worktree, tool checks, existing setup hook, baseline commands | Placement, configuration, admission/readiness records |
| Planning, chat, breakdown, implementation | Every agent, code intelligence, repository prompt context | Story/plan/turn records, scope claims, approvals |
| Build, test, review, final review, judge | Commands and every review agent, evidence collection | Final verdicts/findings/confidence and currency checks |
| Commit, rebase, conflict resolution, merge gate | Git operations, validation, pushes | Commit intent/lineage, confirmed source and FSM acceptance |
| Merge, archive, managed documents | Required Git operations, docs agents, publication, workspace cleanup | Forge REST operations, API-authoritative document claims, merge/archive records |

REQS/SPEC edits still enter through the central API; runners do not independently
accept claims or write the server DB. Filesystem checks in FSM guards become
admitted runner facts, not Git commands inside a database transaction. Operator
worktree mutations, doctor/tool probes, browser/UAT and hooks move with execution.
Agent callbacks use scoped job credentials, not a broad server token. Logs,
transcripts, costs and final results return to the server's existing records;
intermediate agent frames remain observation, never a replacement final verdict.

The server retains a narrow forge **REST** credential for PR operations and
remote SHA confirmation, with no Git, `gh` or `az` CLI execution. Team requires
a forge. No-forge projects are Solo on one box; their plain server Git remote is
an explicit storage/transport exception, not a working checkout or agent host.
Which work a runner takes is its access level (see **Runner Registry**): Private,
Anyone or These projects. Agent login/profile materialization belongs on the
runner; access levels and work-owner authority remain server decisions.

### The same read API, forwarded

The existing diff, changes, blob and file operations share one handler
implementation, extracted with its range logic and path guards. The runner
executes it against its worktree. The server authorizes and forwards the same
method, path, query and body; there is no translated second API. Uncommitted
views require the owning runner. Pushed committed views may use any authorized
online runner of that project.

The server and runner register the diff and file handlers through
`workreads.Register(api, resolver)`. A diff names each side by a full Git blob
ID (`sha`, 40 or 64 hex characters) or a worktree-relative `path` for
uncommitted content. Both blob reads take exactly one selector and the project.
`GET /workstreams/{id}/diff/blob` returns inline text up to 10 MiB per side.
`GET /workstreams/{id}/diff/blob/raw` streams the complete file version as an
`application/octet-stream` attachment, including binary files.

The `workreads` package gets facts beyond the checkout from the resolver's
`Workspace`. The server resolver reads the project database
(`api/workspace_reads.go`). For a placed workstream, `forwardPlacedReads`
(`api/runner_forward_reads.go`) supplies those facts and forwards the read to
the owning runner. An unassigned story (live, closed or merged) falls through
to the server's own route and is answered from its recorded commits in the
server's repository without a checkout. The request frame on the runner's event
stream carries the following information:

- the frame carries ID, placement epoch, method, path, query, headers, host,
  TLS flag and body;
- the headers are the caller's minus its credentials (`Authorization`,
  `Cookie`, `Proxy-Authorization`) and minus hop-by-hop headers, so no operator
  or agent token reaches a runner.

The runner (`runnerconnect.Connection`) replays the request into the same
in-process handler and POSTs the status, headers and body back to
`/runner/requests/{id}/response`. The server checks the answer before
writing anything to the caller: it must come from that runner, and the work
must still be placed on it at the sent epoch; otherwise the answer is dropped
and the caller gets a 409. The body then streams straight through, with no
size cap of its own; the server's existing 30-second `ReadTimeout` bounds how
long a runner may take to upload it.

A cancelled caller sends a `cancel` frame. A runner that is not connected is
refused at once with `runner.offline`, and nothing holds a copy. A stream that
ends with requests pending fails them with `runner.disconnected`. Its end
fences no assignment: the runner's offered and started attempts keep their
phase until a stop or cancel, the stage's own deadline, a later generation, a
move or a close fences them. The runner reconnects on the shared schedule, and stops on a refused credential or a
release mismatch.

**No eligible online runner means “not available”, with the reason.** The server
keeps no saved diff/file responses and has no stale-response fallback or bare
mirror. A story with an offline owning runner has a visible runner-offline marker
in CLI, TUI, Web and Telegram, derived from **one server field**. Reads/actions
explain their availability; another eligible runner may still serve a committed
read. Clients do not infer availability independently from contact timestamps.
Offline mutations are refused and offer an explicit move; there is no durable
queue of pending mutation intents.

The runner initiates the authenticated connection, using its runner credential
and system roots augmented with the hashd CA saved at pairing. Requests to the runner ride its
SSE stream as frames carrying ID, epoch, method, path, query and body. The runner
invokes the shared handler in-process and POSTs status, headers and body under
that ID; cancellation is a frame. This forwarding contract is request/response
only; streaming extensions require a separate decision. There is no direct
server-to-runner connection or second forwarding protocol in this delivery.
Networking is user-managed: see [Networking best practices](REMOTE.md#networking-best-practices).

### Liveness and versions

Connection loss does not change placement. Stories wait, visibly offline; a
partitioned runner may keep working. Its results count if placement has not
moved; the epoch rejects them if it has. There is no automatic reassignment,
grace timer or runner self-fence. The journal keeps process facts for the
server's recovery decision, not its own retry policy. On reconnect, authoritative
check-in notices say either stop the superseded epoch and retain evidence, or
resume the same branch—even after a long absence. A Run's stage keeps running
through an outage; merges outside a Run, the planning sections and the
acceptance-criteria amendment derivation stop on runner loss. A call such a
stage makes while the runner knows it is disconnected waits for the next
connection, within the stage's own deadline and cancellation, and is then sent
once; a call already sent when the connection fails is not sent again and ends
the stage as before.

The decided reconnect policy is 100 attempts at fixed 2 seconds, then growth
of about 1.5x per attempt with small jitter, capped at 20 seconds. Successful
connection resets it to 2 seconds. Credential rejection or release-version
mismatch stops reconnection with a diagnostic. Dead connections use Go's default
TCP keepalive, without a Hashd override or disabling it; there is no application
heartbeat or new detection timer. The operator's baseline is idle 15 seconds,
interval 15 seconds, count 9 (roughly 2.5 minutes), not a guarantee of application
responsiveness or a reason to move work automatically.

Server, runner and clients must use the **same release version**. A mismatch names
which side needs updating. There is no separate protocol number, N-1 compatibility
window, retained legacy fields or capability negotiation. Server-driven runner
updates will install, trial, then commit or roll back at a placement boundary,
never kill a running job. Their mechanics require a later design checkpoint.

### Public Web URL

`web.public_url` is hashd's public Web URL: where people reach the Web UI,
apart from the address hashd-web listens on (`HASHD_WEB_ADDR`), as GitLab's
`external_url` or Grafana's `root_url` are. It is a system-only setting with
the usual precedence (defaults, then the system config), default
`http://localhost:8099`, validated as an absolute http(s) URL with no query,
fragment or credentials (`config.ValidateWebPublicURL`). Links hashd writes
into other systems are built from it as-is: a tracker story created for a
hashd story links to `web.public_url` + `/ui/stories/<project>/<story>`
(`Server.storyWebURL`, read when the story is created), and a Slack alert
direct message carries a link to the alert's record in the Web -- the
story's page, the conversation, or the person's Notifications page
(`Server.webPublicLink`, the rule both build on, read when the message is
sent). While it is localhost or a loopback address no link is written, and
the direct message keeps its action line alone.

### Runner transfer bound

One operator value bounds the agent transfers between a runner and the server.
It bounds nothing else. File references below are under `server/internal/`.

**Name and status.** `runners.transfer_max_bytes` is a system-only setting,
default **128 MiB (134217728 bytes)**, as decided on 2026-10-22. The server
loads defaults plus its ops-root system config at startup and installs the
validated value in the existing `runnerTransferBound` atomic. Changes require
a server restart; project overrides are refused. Invalid types, non-positive
values and values that overflow the result reader's extra-byte check produce
a Diagnostic. An internal receiver without startup configuration still refuses
with 503; zero never means unbounded.

**Measured basis.** The value comes from 24,674 agent transcripts on harpe,
measured 2026-10-22: median 25 KB, p90 444 KB, p99 1.6 MB, p99.9 3.1 MB,
max 9.6 MB. Most of the bytes in the largest transcripts are agent output, not
prompt.

**Covered transfers.** Every non-test reader of `runnerTransferBound` is listed
here: `api/runner_agent_records.go:74`, `api/runner_artifacts.go:119` and
`api/server.go:552`. Agent evidence reads the same value through
`agentarm.Executor.EvidenceBound` and the store's `AgentInputBound` hook.

| transfer | direction | route or call site | enforcing file:line | payload | why bounded | over the bound | unset |
|---|---|---|---|---|---|---|---|
| Agent record delivery | runner to server | `PUT /runner/assignments/{id}/agent-records/{batch_id}` (`types.RunnerAssignmentPath` + `types.RunnerAgentRecordsSegment` + `{batch_id}`), registered at `api/runner_artifacts.go:48`, handled by `handleRunnerAgentRecordPut` (`api/runner_agent_records.go:49`) | unset check `api/runner_agent_records.go:74-78`; `http.MaxBytesReader` `:80-86` | one agent invocation's transcript and attempt facts | read whole into server memory per request | 413 "the agent record exceeds the transfer bound of N bytes", help "Nothing was kept; the delivery is refused, never truncated." | 503 "refuse agent records until the runner transfer bound is set" |
| Agent assignment offer | server to runner | `runnerassign.Store.Offer` (`runnerassign/store.go:131`) calls `checkAgentOffer` at `:147`, before any transaction; `Store.AgentInputBound` (`runnerassign/store.go:94-99`) is wired to `runnerTransferBound.Load` at `api/server.go:550-552` | `runnerassign/store.go:577-610`: unset `:588-590`, encoded size `:591-593` | the JSON-encoded `RunnerStageInput`, including the server-rendered prompt (`types/wire_runner_agent.go:24-27`) | stored whole in a system-DB assignment row | `Offer` returns the error "the agent assignment is N bytes, over the runner transfer bound of M bytes"; nothing is stored | `Offer` returns `runnerassign.ErrAgentInputUnbounded` (`runnerassign/store.go:107-108`), a Go error to the offering caller, not an HTTP status; nothing is stored |
| Agent evidence input slots (#2597, 29566c51a) | server to runner | placed by `agentarm.Executor.placeEvidence` before the offer, then fetched by the runner with `GET /runner/assignments/{id}/artifacts/{slot}` (`api/runner_artifacts.go:46`, `handleRunnerArtifactGet` at `:362`) | `Executor.EvidenceBound` `agentarm/agentarm.go:53-55`; unset `:190-193`; per file `:252-254`; slot `MaxBytes: max(info.Size(), 1)` `:255`; offer re-check `runnerassign/store.go:595-597` | each evidence file the stage grants its agent to read | one value bounds both directions, so evidence a runner is given fits under the bound its records and result are held to | an adapter error: the launch is refused, never truncated; at offer, "agent evidence S is N bytes, over the runner transfer bound of M bytes" | an adapter error, "evidence files are refused until the runner transfer bound is set"; at offer, `ErrAgentInputUnbounded` |
| Agent result body | runner to server | `POST /runner/assignments/{id}/result` (`api/runner_artifacts.go:53-104`), middleware `limitRunnerResultBody` (`api/runner_artifacts.go:106-154`), which uses the bound only when `ownAgentAssignment` holds (`:118`) | unset `:118-124`; read with `io.ReadAll(io.LimitReader(..., limit+1))` `:135`; over `:147-151` | the agent stage result | read whole into memory before huma decodes it | 413 "The runner request exceeds its delivery limit", detail "The request body is over N bytes, the most this request may be. Nothing was recorded." with `limit_bytes` data | 503 "refuse the agent result until the runner transfer bound is set", detail "Nothing is accepted unbounded; the bound is an operator value. Nothing was recorded." |

**One value, both directions.** `api/server.go:550-551`: "One transfer bound
both ways: the agent assignment the server offers and the agent records the
runner delivers back." `runnerassign/store.go:94-98`: the offer bound is "the
runner transfer bound the agent-record receiver applies, so one value bounds both
directions". The offer, the evidence, the result and the records share one
ceiling. That does not mean every response fits: each check covers only its own
body. An agent record carries the invocation's transcript, which holds the prompt
plus the agent's retained output (for Claude stream-json, only the terminal
result envelope, `agents/transcript.go:99-103`), so an offer that passed near the
bound can still leave a record or result that gets a 413. Raising or lowering the value moves
all four rows above together on restart, and none of the rows below.

**Not covered.** These runner transfers have their own limits, unrelated to
`runnerTransferBound`:

| transfer | limit | enforcing file:line |
|---|---|---|
| Non-agent results (command, commit, workspace) | `runnerResultMaxBodyBytes` = 1 MiB | declared `api/runner_artifacts.go:33-36`, applied `:117`, enforced `:147-151` |
| Artifacts (bundles, source manifests and changes, stdout/stderr, reports) | the per-slot `MaxBytes` the server chooses at offer time, validated at most `types.MaxArtifactBytes` = 2 GiB; bundle ingress uses the same ceiling | `types/wire_runner_assignments.go:19-21` and `:37`; `runnerartifact.ErrTooLarge` `runnerartifact/artifact.go:37-38`, raised at `runnerartifact/files.go:55`; upload 413 `api/runner_artifacts.go:293-296`; ingress `api/ingress.go:51` |
| Live output delivery: runner `runnerconnect/live.go` (`liveOutput`) to server `POST /runner/assignments/{id}/artifacts/{slot}/append`, `handleRunnerArtifactAppend` (`api/runner_artifacts.go:314`), stdout/stderr slots only | no limit of its own: appends are bounded cumulatively by the slot's `MaxBytes`; over it, 413 "slot S would exceed its limit of N bytes", help "Nothing of this append was kept." | `runnerartifact/live.go:85-89`; 413 at `api/runner_artifacts.go:348-351` |

**Corrections to the request that filed this section.** The code differs from
the request text in these places:

- Live output has no separate limit. It appends to stdout/stderr slots bounded
  by each slot's `MaxBytes`.
- The offer refusal is `runnerassign.ErrAgentInputUnbounded`, a Go error
  returned from `Store.Offer` (called in production by `api/runner_offers.go`),
  not a 503 at the offer.
- WF.md has no runner section, so this inventory lives here.
- An evidence slot's `MaxBytes` is `max(size, 1)`, not exactly the file's size:
  an empty file gets a 1-byte slot.

### Price overrides

`pricing.overrides` is a system-only setting holding exact per-model contracted
token rates (USD per token) applied before the built-in price catalogue. Project
overrides are refused. Reads and writes are restricted to server administrators
(in solo mode the single user is an administrator): non-administrators get 403
on direct reads (`/config/get`, `/config/show` for `pricing` or
`pricing.overrides`) and see the key omitted from bulk config reads.

Each entry is an object with required strings `provider`, `model`, `name`,
`currency` (`"USD"`), and `effective_from` (`YYYY-MM-DD`, provenance label
only), optional string `region`, and at least one finite non-negative numeric
rate (`input`, `output`, `cache_read`, `cache_write_5m`, `cache_write_1h`).
Exact `(provider, region, model)` tuples must be unique, and unknown fields are
refused with `config.price_override_invalid`.

Because a remote team administrator cannot edit the server host's `config.yaml`,
`pricing.overrides` is the one list key `PUT /config`
(`hashd config set pricing.overrides '<JSON array>'`) accepts: it validates the
JSON array as a whole and replaces any stored list, leaving the file untouched
on refusal. Passing `[]` clears the list; `POST /config/reset`
(`hashd config reset pricing.overrides`) removes the key.

### Local-proxy rack rates

`pricing.rack_rate_proxies` is a system-only sibling of `pricing.overrides`, loaded, validated, set, reset and omitted from bulk config reads the same way. Each entry names exactly one of `model_provider` (a Codex `model_provider` id) or `base_url` (the exact base URL a Claude or Codex launch was redirected to, without a trailing slash), and the first-party `provider` whose catalogue rates apply. A call through a listed proxy keeps its model and tokens and is priced from the catalogue under that provider as an estimate, never as a reported figure; price overrides still take precedence. A call through an unlisted proxy stays unpriced with `custom_endpoint_provider_unresolved` or `codex_provider_not_priced:<id>`. An invalid list is refused with `config.rack_rate_proxies_invalid` and leaves every proxied call unpriced with `rack_rate_proxies_invalid`.

### Plan quota

An OpenCode call to a plan-quota provider (`zai-coding-plan`) that OpenCode reports as $0 is recorded as a reported $0 with basis `plan_quota`; a positive figure (a paid `small_model` or subagent step) or a refused one is kept as OpenCode gave it. Reports count it, and a historical reported $0 from the same provider, in `coverage.plan_quota`, never as a dollar-priced call. Stored rows are never rewritten.

### Unpriced reasons

A Bedrock part that names an inference profile but has no rate records its model, region and profile scope, for example `No rate for Bedrock model eu.anthropic.claude-sonnet-4-5-20250929-v1:0 in eu-west-1 (geographic cross-Region inference profile)`.

Every reason the pricing code records is one of a closed set of kinds with typed arguments (`server/internal/agents/cost_reasons.go`), formatted into text once where the capture builds the record. A kind that existed before keeps its stored text, so historical rows group as before.

### Cost makeup

Every served cost figure -- a window, row, bundle row, series bucket or model row -- carries a `makeup` the server decides once (`reportCostUsage.makeup`). Four buckets: `reported` (the agent's amounts, plan quota excluded), `estimated` (complete and partial calls at list rates), `plan_quota` (calls at $0) and `no_rate` (unpriced, partial, not-captured and unreadable calls, with that figure's own uncapped reasons); a partial call is in both `estimated` and `no_rate`, and a model row counts each call once by its parent call's class. `approximate`, the "~" mark, is set by `estimated` or `no_rate` calls, never by plan quota or reported calls alone. `lines` has one line per bucket with calls, in bucket order (a dollar bucket only when it has dollars): `$9.80 reported by the agent`, `$2.50 estimated at list rates`, `41 calls in plan quota ($0)`, and `12 calls without a rate`, followed by `: <reason>` for exactly one reason or ` (see How this was priced)` for several. Clients render the served mark and lines verbatim, and combine marks only across served buckets.

## Project Commands And Build Side Effects

The project-side `commandcursor` store records a runner command's immutable
reservation and consumption receipt. Consumption and an optional owning-workflow
FSM exit share one project DB transaction; runner authorization and evidence
acceptance remain in the system DB (see
[the assignment contract](design/runner-assignment-contract.md)). Workstream
generation fences replacement decisions, owner changes, new runner claims and
source resets. Exact workflow cancellation is recorded before the engine call in
an indexed `command_cancelled` timeline event; it withdraws authority without
claiming the process stopped. A late result is evidence only, and replay of a
consumed receipt adds no transition or event. A running stage's result counts
unless its story was cancelled, reset, replanned, rejected, closed or
reopened, its requirements were edited, a merge/resolve started, or its PR was
merged or closed on the forge. A cancellation is recorded against the exact
execution (above); each of the others advances the workstream's command
generation in its own write (`fsm.supersedesCommands`, the reset routes, and
the PR watch's `pr_merged_on_forge` record or `abandoned` condition through
`advanceForForgeEnding`, which carries the generation it advanced to; it reads
the status inside that write and advances nothing while hashd's own merge
runs, since that merge owns the PR). The
workstream's status is not part of ownership: a PR watch move such as
`pr_open` -> `pr_approved` changes nothing about the work. Neither is the
branch head; a result that depends on it is judged where it is used (the final
review's currency, the commit's compare-and-set). A whole stage displaced while
it runs -- its workstream's generation, branch or placement moved after its
occurrence was recorded (`commandcursor.Occurrence.Displaced` names which, and
names the forge record, who merged the PR and when or when its close was seen,
when that record made the first advance past the stage's generation) -- has its result refused with a
Diagnostic naming the change and the run-retry next step (`staleWholeStage`). Its owning workflow is woken even though the occurrence is
no longer current (`wakeRunnerOwner`), and the owner's read ends on the recorded
refusal (`wholeStageRefusal`) whether or not the occurrence is current again by
then, instead of reading as pending until the stage's deadline. A stage whose
own execution was cancelled or whose occurrence was closed, or whose run claim
moved to another run, still reads as a superseded claim.

A run's whole stage whose occurrence has no command cursor row in the store
(`commandcursor.ErrOccurrenceMissing`, only for the cursor row itself) is read
as `RunnerAssignmentMissing`, carrying its binding and, as its cause, the
failed read it replaces. `waitRunnerAssignment` maps it, from a woken read or
the final read, to the stage's failed ending `RunnerStageAssignmentMissing`
(`stageAssignmentMissingFailure`) for a lane run's stage with a deadline,
behind `runnerWaitMissingRecordChange`; story operations, commands, stages with
no deadline and recorded histories keep the failed read. The ending carries its
Diagnostic inline and hands on no occurrence, so `RunnerWriteResult`,
`RunnerFinishRun` and `RunnerNotifyRunOutcome` authorize on the run's execution
chain (`checkRunExecution`) and no story transcript row is written.

The server learns of such a stage from its runner. When the journal check-in's
assignment-state read answers not-found for a whole-stage entry, the runner
attaches that entry's journaled execution (`types.RunnerExecutionRef`) to the
`binding` problem it reports. `runnerassign.ObserveJournal` returns the
execution to check-in only when the problem's attempt matches the execution
and the assignment row is actually absent; a row held by another runner does
not count. `WakeUnknownAttemptOwners` treats the execution as outside input and
wakes nothing unless every check passes: the server is this one, the runner is
the authenticated one, the project and workstream exist, the run claim is the
execution's run, the placement admits its runner and epoch, and the
occurrence's cursor row (cursor id = assignment id) is absent. That row names
the owner, so the run's newest `run_started` is used to find the run's
execution chain instead. The server describes the current root, requires it
Running on that chain, and signals `RunnerOwnerWake` with the exact binding to
the root and to each pending `run-cycle:` child. An owner bound to another
occurrence ignores the wake. The owner's reread ends the stage as above.
Executions that have already closed are skipped. A read or signal failure answers the
check-in with 503, as a settlement wake failure does. Problems are never
acknowledged, so the runner's next check-in reports the attempt again.

A runner request -- a stage batch, an artifact upload, an agent lifecycle
notice, or a finished stage's result -- is sent again exactly when the server's Diagnostic answering it
carries a transient catalogue code (`failure.ClassTransient`), today
`runner.request_not_applied` (`failure.RunnerRequestNotApplied`). The server
stamps that code only where it refused the whole request before applying any
of it: the body read timing out before batch dispatch or atomic artifact
publication, the result handler's unreadable artifacts or result report and
its acceptance transaction failing to begin, the runner
credential and owner lookups, and an invocation-end notice whose stopped-event
write never began. No HTTP status or source string takes part: an
answer with no server Diagnostic (a transport failure, a lost response, a
malformed reply) or with any other code or none is not replayed. The client
repeats the same bytes on the existing reconnect schedule, within the caller's
context, counts every attempt toward the stage's usage, and defers the stage
fault latch until recovery ends. A dispatched operation failure is not
replayed, whatever its code: a batch can commit a prefix before failing. This
is whole request retry, not resumable upload; all body limits and deadlines
are unchanged.

A finished stage's artifacts are synced through the existing artifact store
under its private journal directory. The whole-stage journal's `finished_result`
then records the control envelope and canonical digest before the first upload.
Large returns retain the original `result_report`; delivery never reconstructs
its uploaded bytes from decoded data. After cleanup joins, delivery uploads the
saved artifacts and submits the saved envelope through the existing routes.
The dispatcher retries on the existing reconnect schedule and recovers pending
entries on reconnect or runner restart without executing stage code. Delivery
does not inherit the execution deadline, and runs separately from heartbeats.
An identical accepted result recovers its receipt, including after a lost reply
or server restart. Only a verified durable acceptance releases local upload
copies. Existing execution fences remain authoritative; fenced results keep
their evidence and refusal. A non-fencing refusal remains pending and visible.

Whole-stage execution settlement uses the existing `runnerjournal` atomic-file
store and `StageJournal` check-in, including heartbeat check-ins. Its separate
custody arm binds the complete execution reference, launch nonce, process
incarnation, machine ID, journal filesystem identity and kernel boot ID before
the start RPC. The returned start receipt is persisted before workspace entry;
an ambiguous response is reconciled without executing again. Workspace holds
persist each acquired lock's path and filesystem identity before repository work.
Cleanup errors remain separate from the business outcome, including preparation,
secondary repositories and deferred release. A cleanup observation is written
only after the invocation returns through all cleanup. Delivery rechecks the
original exclusions: temporary contention with another story preserves the
joined fact and is checked again at the next ordinary check-in, without a new
timer or stage retry. A verified normal-result receipt plus cleanup is retained
as a terminal journal marker, so completed stages do not cause assignment reads
on every future heartbeat. Normal completion does not probe exclusions held by
later stages. The saved custody and cleanup evidence remain.

`runnerassign.ObserveJournal` validates every execution/start/custody binding
under the authenticated runner identity and writes the append-only settlement
and existing runner-change notification in its system transaction. The receipt
acknowledges the exact observation digest after commit. Lost replies resend the
same fact. A refused observation instead receives a durable problem acknowledgment
bound to its attempt and digest; other entries and the heartbeat can still commit.
Database failures acknowledge nothing. Assignment outcomes and command cursors
are untouched. Historical
placement is checked against the original input, not today's placement. Reads
expose `outcome unknown; execution settled`; real late results remain evidence.

Unavailable platform identity is retained at custody with the reason; it never
refuses an ordinary stage start. The same journal owner can still report its
joined cleanup. After restart, absent original identity cannot be filled in
retroactively: it requires reviewed operator recovery with the missing proof
named in a Diagnostic.

Linux reboot proof reads `/etc/machine-id`, `/proc/sys/kernel/random/boot_id`,
the journal directory's device/inode and `/proc/self/stat` process start ticks.
The same authenticated runner must retain the exact machine and journal
filesystem identities, and either the boot ID changes (`rebooted_and_excluded`)
or, on the same boot, a later runner process kills the attempt's systemd user
scope units its custody recorded at start (`restarted_and_killed`). All
recorded lock identities must still match and their exclusions must be free.
Unsupported or unreadable platform identity, copied state, a same-boot death
whose launches ran without scopes, a failed scope kill, missing custody or
unresolved cleanup refuses settlement with a Diagnostic. No PID scan, containment policy,
new deadline or stage retry is introduced.

Every project command -- build, test, fast check, merge-gate and post-rebase
verification, required checks, the baseline -- runs through
`mergeflow.RunProjectCommand(ctx, CommandSpec) (BuildRun, SideEffectReport,
error)`. Its unexported `runBuild` adapter delegates process execution to
`commandexec.Run`: argv, workspace directory, the caller's existing timeout/pipe
bounds, and environment policy go in; stdout/stderr, exit status and launch or
cancellation facts come back. The runner reuses `childenv` and `procgroup` and
has no Hashd database or workflow access. Executable lookup is shared with
verdict fingerprinting. It does not dispatch remotely or accept remote verdicts.
The existing command entry point still collects evidence before applying cleanup
and remains the only caller of that runner. A repo's `build_side_effects` policy
(`restore`, `clean`, `ignore`: worktree-relative git pathspec globs; the
project config for a single repo, the `project_repos` row in multi-repo,
plus `merge_gate_discard_paths` as restore entries at the merge gate) is
applied after each run from a status taken before it: a tracked `restore`
path the command changed from clean is restored to HEAD, an untracked
`clean` path it created is removed (never through a symlinked directory),
and a `restore` path already dirty before the command is never touched and
is reported as an edited build-owned path. What the policy did is one
`build_side_effects` timeline row. The probes that must observe what a build
writes -- the ownership probes, the heal, the rebased-tip regeneration, the
committed-breakage probe's throwaway worktree, package-manager queries --
pass empty `Effects`. `mergeflow.StageWorktree` replaces both `git add -A`
sites (test stage, commit stage) and never stages a policy path; an edited
`restore` path parks the human commit gate in every autonomy mode, and only
an operator's approval stages it. The dirty checks after implementation and
at the merge-gate heal leave `ignore` paths out.

Setup artifacts use the setup hook's own before/after untracked listing in both
provisioning and cold workspace preparation. Newly untracked literal paths are
reported through `setup_untracked` and retained in that worktree's Git metadata
(`hashd-setup-untracked`), so a sibling or rebuilt checkout cannot inherit old
ownership. Repair admission, dirty checks and staging exclude these paths only
while untracked; tracked work and preexisting paths remain protected. Ownership
is by path, regardless of a later replacement's contents or symlink target.
Missing receipts exempt nothing: old workspaces and interrupted observations
need re-provisioning. No repository ignore file is edited. Repair admission also
honours the repo's existing `build_side_effects.ignore`; Restore and Clean do not
grant repair ownership. Preservation and rollback inventories remain unfiltered.
Regeneration commits use the same exclusion. The merge-gate heal retains its full
original stash and restores only setup artifacts from that stash for its build
probes; failure reapplies the whole original stash, and success leaves setup
artifacts untracked.

Every agent stage, every project command above, every workspace hook and
`browser.app_cmd` launch with the project environment: one table,
`project_env`, one row per entry (repo, name, type, value, as_file, version),
read for a launch by one function, `projectenv.Store.Resolve` -- the scope's
entries (the project's, with the target repo's over them by name), resolved
for the work owner, so a replaced secret, a changed entry or a reassigned
owner's credential is a later launch's. The `/projects/{name}/env` routes
are the table's only writers. The host that runs the work binds the source
on the context its launches run under (`commandcred.WithProjectEnv`), and a
launch asks it through `commandcred.ResolveProjectEnv`: a runner's stages
bind the server's answer for their assignment (`runnerconnect.ProjectEnv`,
the `env` request of the runner credentials route), asked once per stage and
held for that stage, and the server's own activities its resolver
(`workflows.ActivityHost.ProjectEnv`, `api.Server.ResolveProjectEnv`) -- the
planning activity for its story, which has no workstream. A worker started
without the resolver binds a source that refuses, so a launch never runs
without its entries. An agent launch whose context carries no source -- one
the server makes itself -- asks its run host (`agents.RunHost.ProjectEnv`,
`api.Server.AgentProjectEnv`). `childenv` composes the answer as the one
project environment layer of every kind of child: value,
secret and credential entries as their values, host entries read from the
launching host's own environment, and each as-file entry's variable holding
the path of a read-only file `commandexec` writes for that one launch under
the context's secret-file root (`commandcred.SecretFileRoot`: the ops
directory's `exec-secrets/`, swept at server start, or a runner's record
root), opens to the stage fence and removes once the launch ends. Every
secret and credential value is replaced by `[REDACTED]` in a project
command's and a hook's output and in evidence read outside its streams
(`commandexec`'s scrub writer and `Request.Redact`), including a value split
across writes or across stdout and stderr; an agent's output is not
scrubbed. `browser.app_cmd`, which `browser.StartApp` starts outside
`RunProjectCommand` for review and planning browser checks, streams its
output to the app log through `commandexec.Request.ScrubbedOutput` the same
way. An environment that cannot be had -- an owner hashd cannot determine, a
credential the owner lacks, a secret that does not open, files that cannot
be written -- refuses the launch before anything starts, with a
`commandcred.CredentialRefusal` whose Diagnostic reaches the work's durable
failure record; a refused browser start skips the browser check with a
warning carrying it. The environment's digest keys the launch's verdict (see
the test verdict cache) and is carried with a failed run (`exec_env_sha256`)
into its re-run, the committed-breakage probe, the merge-gate base comparison
and resolve recovery, which each run only under the same digest.

## Logging And Transcripts

The Go agent runner captures stdout and stderr in stage logs and writes attempt
blobs containing the prompt, output, and execution metadata. `agent_calls` stores
agent/model, timing, reported token usage, an immutable calculated token-cost
snapshot, and the person the call acted for (`acting_user_id`, NULL when the
launch acted for no one); run records hold stage outcomes. For a call a remote
runner ran, the person is the owner the server issued with that assignment or
launch, never one the runner reports. Calls recorded before migration 000273
took their story's owner at upgrade. Cost collection, pricing provenance,
and per-harness coverage limits are documented in
[Cost Capture](design/cost-capture.md). These cost fields are storage-only, not
new reporting or public response fields.
Log/blob and agent-call persistence failures warn rather than guarantee capture.
A chat turn's launches run on a runner; the server keeps one record of each,
in the stage-log format, under the conversation's delivery root in place of
the runner's transcripts, and logs a failure to write it beside the turn
(**Chat context and evidence**).

Story and run transcript entries use the `transcripts` table, separate from
`events`. Entries written through `transcriptstore` retain bounded inline content
and a full-content blob; milestone rows may contain only inline content.
The server exposes transcript and event reads over REST.

`GET /stories/{id}/transcripts` returns the existing whole array when none of
`cursor`, `direction` or `limit` is present. Naming any of them selects a page;
an initial request without a cursor returns the newest page (40 entries by
default, at most 100). Web Transcript and TUI `[L]` use pages, retaining at most
200 entries and fetching the existing `GET /transcripts/{id}` detail on open.
CLI whole-history, lineage and chat reads retain the whole-array response.
The page projects each entry type according to its list presentation: large
agent bodies and test captures open through the detail link, while human
decisions, stop errors and other approved whole types retain their content.
List rows retain phase, recorded outcome facts, retirement facts, bounded
failure reasons and stored size; unknown types remain whole.

Pages use the shared read-only pool and one snapshot. Indexed key reads select
the entries before loading their evidence. Older/newer cursors retain the
stored `(created_at, id)` order; a separate insertion-ID cursor catches late
timestamps without a time overlap. Every entry carries its own cursor so an
evicted edge can be fetched again. Updates are read every two seconds while
the view is visible. Deletes, corrections and run-log retirement invalidate
held cursors and return the newest page with `reset=true`; clients discard the
old window and announce that history changed.

When a story closes (implemented or abandoned), the run directories under
`ops_dir/runs/<project>/<run_id>` of its workstreams are deleted, by the close
or by the periodic sweep, deciding by story state only. The one file kept is a
transcript blob whose content the database row holds shortened
(`transcriptstore.Shortened`): it is the only full copy. Before the first file
goes, the pruner writes the run's `run_logs_retired` event row
(`eventbus.RecordRunLogsRetired`). That record governs every server read of
the run's directory (`eventbus.ReadRunLogsRetirement`), over whatever files an
interrupted prune left, and a retired run's read reports its Diagnostic (source `run.logs_retired`, naming the
story, its closing state and the retirement date, never a path) instead of a
bare not-found: the run-log read and stream (410), the gitleaks status (410),
runner agent-record delivery (410, nothing kept), and the review prompts'
build and test evidence, which state the fact in place of the log. The run-log
read and stream take the newest run from the `runs` table, since the
directory-name scan cannot see a deleted run. The full-transcript read returns
the row's content for a blob missing from a retired run only when the
retirement record lists the row as a duplicate: the pruner judges each blob by
its size and records those rows with the retirement, before any removal,
because the stored content alone cannot tell a whole row from a shortened one.
Any other row still reports the missing blob.

The close-time prune runs after the closing transition commits and after the
closing operation is done with the directories, and it is best-effort. A
failure or a skip is logged and never fails, undoes or delays the transition.
The sweep finishes what it leaves. An abandon through `POST /stories/{id}/close` prunes
after `closeWorkstreamFully` has torn the workstream down and the handler has
released the project lifecycle lock, which the pruner takes itself. A
`POST /stories/{id}/cancel` that abandons a story (a queued story, or its first
draft) prunes after it has released the lock and its admission, since a
workstream can be linked to such a story. The generic
transition route prunes beside its other post-commit effects
(`storyTransitionCommitted`) whenever it moves a story to `implemented` or
`abandoned`. A merge closes its story inside the MergeArchive activity
(`markStoryImplemented`), which still reads the run directories, so the prune
is not done there. `runMergeArchiveLocked` runs it after the archive succeeds, as a separate
activity (`MergePruneStoryRunDirs`, single attempt, 60s schedule-to-close
bound so an activity no worker picks up cannot hold the workflow open, reporting
success whatever the prune did) through the ActivityHost `PruneStoryRunDirs`
binding (`api.Server.PruneArchivedStoryRunDirs`). That covers every
MergeWorkflow route and the run workflow's external-merge leg. The calling
execution, by workflow ID and run ID, is the caller, so it alone does not hold
the directories: a replacement started under the same workflow ID while the
activity was pending does, and neither caller writes into a run directory after the
archive returns. Any other workflow of the workstream still in flight makes
the pruner skip it and leave it for the sweep. A busy archive lock runs no
archive and prunes nothing. A history recorded before the prune shipped
(`prune-run-dirs-after-archive`) schedules none.

The periodic sweep is a leg of every housekeeping sweep (`RunHousekeepingSweep`). Its
candidates are the workstreams with `runs` rows of the project's `implemented`
and `abandoned` stories (`ListClosedStoryWorkstreamsWithRuns`), oldest first,
so it also retires stories that closed before pruning shipped. One sweep
visits at most `runDirSweepWorkstreams` (20) of them, starting after the last
one the previous sweep visited and wrapping around (`runDirSweepWindow`), and
hands each to the same pruner the close paths call, limited to that
workstream, with no caller workflow; a backlog drains over later sweeps. It decides by story state alone, with no age, setting or
schedule of its own. What survives is the shortened transcripts' blobs and the
database rows. It never touches an open story's runs, a closed story's
workstream with a workflow in flight (an unreadable liveness counts as in
flight and as an error), a story-less workstream's runs, or a directory under
`runs/<project>` that no run names. Its counts are the sweep's
`run_dirs_deleted` and `run_dir_errors`, the errors also counted in `errors`.

Archived transcripts can expire by age. `retention.archived_transcript_days`
(system or project; default 0) set to N > 0 adds a leg to every housekeeping
sweep (`expireArchivedTranscripts`, `api/transcript_expiry.go`); 0 or unset
skips it, and an invalid value is logged, counted in `errors`, and expires
nothing. Its candidates are the project's terminal stories
(`fsm.IsTerminalStoryStatus`) whose `ended_at_ns` is more than N days ago and
that have an expirable row (`ListExpiredTranscriptStories`). A story whose end
is unknown (NULL) never expires. A story's expirable rows are the
`transcripts` rows recorded under it (`story_id`) or, when a row names no
story, in a run of its workstream, except a row a lineage capture links
(`intent_capture_links`, `ref_table = 'transcripts'`, the rows the workstream-delete trigger spares)
and a row another story cites through `story_evidence_uses` while that
citation stands; the citing story's end releases it, and a later sweep expires
the row. One sweep visits at most `runDirSweepWorkstreams` (20) such stories,
rotating with its own cursor as the retained-log leg does (`storySweepWindow`).
Per story it takes the run-dir pruner's project lifecycle lock and admission
gate, re-checks under them that the story is terminal and ended before the
cutoff while listing its rows, and skips the story while any of its
workstreams has a workflow in flight (`workstreamWorkflowInFlight`; an
unreadable liveness counts as in flight and as an error). It deletes the rows
in one write whose condition repeats the story's state, end and both
exclusions, so a story reopened in between keeps its rows, and only after that
write commits removes the deleted rows' blobs, wherever they live (a run
directory, or `<projectDir>/transcripts/<uuid>.txt`; resolved by
`transcriptBlobLocation`, an already-missing file counting as removed). A
write that rolls back therefore leaves every row with its blob. A blob whose
removal fails after the commit is logged and counted in `errors` and stays on
disk with no row naming it; no later sweep retries it, since recording pending
removals durably would need a schema migration this leg does not add. This leg deliberately does not keep the
shortened blobs and rows the run-dir pruner keeps: the record itself has
expired. Deleting a row drops its `story_evidence` reference
(`transcript_evidence_deleted`), and the same sweep's `CollectEvidence`, which
runs after this leg, removes the unreferenced evidence file; a run directory
left holding only empty directories is cleared by the run-dir leg. Story,
workstream, run, event and lineage rows and `agent_calls` /
`agent_call_costs*` stay, so cost is unchanged. Paged transcript views reset
through `transcript_page_deleted`. An expired story records no expiry fact:
its transcript reads return the rows that remain. Story-less rows (project
chat, discovery) and the shared planning stage logs under
`<projectDir>/runs/<family>/` belong to no story and never expire. The sweep
reports `transcripts_expired`, which the tick (`HousekeepingResult`) sums
across projects.

Operator surfaces show the same fact. Where a served standing record (workstream
detail, snapshot and list, story rows, and the `GET /events/{id}` Diagnostic
their `--details` expansion hydrates from) or a snapshot gate cites a path under a
retired run's directory, the server rewrites it on read, through
`runDirCitations` in `api/current_error_diagnostic.go`. A cited path is an
absolute one under `<ops>/runs/<project>/<run_id>/` or the merge-gate records'
run-relative `run <run_id>: stages/<file>` (`eventbus.RunLogCitations`). A help line or fact
becomes the retirement fact, a path in other text is marked no longer kept, the
fact is added to the facts, and a gate's `transcript_path` becomes the fact
(a gate citing one only in its reason carries the fact in its reason).
The stored record keeps its path. Transcript rows (the run-transcript, story
transcript and `GET /transcripts/{id}` reads, and a lineage saved prompt) are
database records and evidence, served whole by the unpaged and detail reads with `logs_retired` beside
them: the retirement fact of the run whose duplicate blob was deleted, and of
every retired run a log cited in their content or data belongs to. `hashd log
--transcript` and `--full`, `hashd lineage` (beside a saved prompt), the web and
TUI story transcripts and their complete-entry views render it beside the
entry. A retirement changes `logs_retired` without changing any row, so the
transcript change-detection read (`GET /stories/{id}/transcripts/count`) also
reports the project's retirement count (`logs_retired`). Web and TUI paging
cursors carry that count and reset on a change; the server resolves retirement
facts against the full selected evidence before projecting list rows. `@timeline` hands an agent
the content as stored with that fact after it. Clients render the server's text: the TUI log
panel shows a run-log refusal's Diagnostic in place of "No runs found" or a
reconnect loop.

Agent prompts use stdin, not prompt-sized command-line arguments, across agents.

## Reporting

The shared reporting design, including the durable records reports draw on, is
in [docs/design/reporting/README.md](design/reporting/README.md).
The epoch timestamp Arc for `agent_calls.created_at` and a story's
`implemented_at` is in
[implementation.md](design/reporting/implementation.md#epoch-cutover-indexes-and-retirements):
nanosecond values written by the production writers, the indexed reader
cutover, and the text retirement (all built): both times are now stored only
as `agent_calls.created_at_ns` and `stories.implemented_at_ns`.

### Lifecycle records

Lifecycle instants use nullable INTEGER epoch nanoseconds. A NULL endpoint
means no recorded instant, not zero or the time a reader asked. Story start is
the first owned planning-slot acquisition (`stories.started_at_ns`); terminal
story transitions stamp `ended_at_ns`. Draft failure does not finish a story.
The start survives retries, and a nonterminal transition clears the current
end. Creation and implementation-success time retain their separate meanings.

`microcommits` records each planned or FIX item independently of the Markdown
plan. The plan remains the authored specification. Its accepted write and the
item's membership/completion records share one database transaction through
`RecordWorkstreamPlanCAS`. An ordinary edit retains identity; an explicit
replan retires its replaced tail and reuses no retired row even when an authored
COMMIT label repeats. The kept prefix retains its identity and recorded times.
Plan-carrying FSM transitions check external guards before their existing
write transaction; recording lifecycle facts must not move those checks under
the database write lock. A refused write leaves neither a changed plan nor
partial lifecycle records.

`stage_executions` keeps occupancy endpoints and runner process endpoints as
separate columns on the occurrence. Agent accounting remains in `agent_calls`,
with nullable `stage_execution_id` attribution rather than duplicated totals.
Parent and child stage intervals overlap and must not be summed as disjoint
work. Content-owner acquisitions and exits record planning/editing occurrences
in their existing owned transactions. An old execution whose start is unknown
can still record its accepted end without inventing an earlier instant.

The upgrade's versioned backfill creates current plan membership with unknown
times and copies directly recorded terminal story facts. No historical
duration is inferred from update timestamps or a later cycle. It runs once
before schema-version stamping, on both system and project databases; its
populated-copy rehearsal is outside the ordinary test suite. These record
writes do not switch existing report readers or alter the legacy run row's
cycle semantics.

### Activity report facts

Activity and workstream stage reports read event headers plus
`event_activity_facts`, one child row for each `stage_changed`,
`command_consumed` and `run_closed_externally` event. The row stores stage state,
wrapper classification, occurrence role, observed cursor and the engine's
recorded close time. Event payloads remain full evidence for detail reads;
report queries neither fetch nor parse them. The existing interval classifier
still decides which stages count and how their boundaries pair.

`db.Queries.RecordEvent` and `RecordRunClosingEvent` atomically store the event
and its facts, using the same decoder for typed and generic event writers.
Emitters retain ownership of publication after commit. An observed cursor is
an immutable evidence snapshot, not an authority link: a `stage_record` can
name a cursor without a trusted stage link, and deleting the trusted cursor
must not change the historical report. The event owns its facts by cascading
foreign key.

The forward schema migration creates the table and covering indexes. Its
versioned Go finish step backfills all eligible historical events with the
same write decoder before stamping `user_version`; a failure rolls back the
backfill and a restart resumes it. Blank databases get the current authored
schema directly. This runs on both project and system databases during upgrade,
not on report reads. The release's populated-copy rehearsal is external to the
regular test suite.

The project query seeks on project, event type and its lower time bound. The
workstream covering index retains its `(workstream_id, id)` prefix so existing
stage-stop queries keep their indexed ID ordering. The separate
project/type/workstream index remains for readers which constrain that key.

### Recorded line counts

Line counts are recorded at two points. When the implement loop's commit stage lands a microcommit's commit, the server records that microcommit's lines added and removed over the range its landed commits occupy, in `microcommit_lines`. When the merge archive moves a story to implemented, it records the story's lines added and removed in the same story-content write that stamps `implemented_at`. A story's count is the final count of its only linked implementation workstream; when that linkage is inconsistent the story is archived without a count. Reports' lines figure comes only from these stored story values: the Reports read runs no git. For recorded finished work, GET /workstreams/{id}/changes reports the same stored values.

## Traces

Each hashd process records spans of its own operations with the
OpenTelemetry Go SDK (`server/internal/tracing`): it writes them to local
trace files, and sends them off the machine only to an OTLP collector the
operator sets (**OTLP export**, below).

What is spanned, each at its one chokepoint:

- HTTP requests (`tracing/httpspan`): the API server's, through its
  outermost middleware (`api/request_spans.go`), and the forwarded reads a
  runner answers (`runnerconnect/forwarded_reads.go`), named
  `<method> <route pattern>`, or `<method> unmatched`. A 5xx fails the span;
  its cause is the error the response was rendered from, whole -- a huma
  handler's returned error or a Diagnostic written through `apierr.Write` --
  or the status phrase when there was none. Event streams are not spanned.
- Agent stages: `agents.RunStageWithOptions`, named by the stage; a runner's
  whole-stage run, likewise by stage (`runnerconnect/whole_stage.go`). A
  stage that delivers a failed outcome with no error (a QA gate not passed, a
  rejected push, an unrebased branch) fails its span with the outcome's code
  (`runnerconnect.outcomeFailureOf`).
- Configured build and test commands, wherever they run (test stage, merge
  gate and its recovery, resolve, provisioning's baseline), each under its
  own `command build` or `command test` span: `mergeflow.RunProjectCommand`
  spans a run whose `CommandSpec.Phase` names it. A failed run's cause is how
  it ended, never its console.
- SQL statements on hashd databases (`db/statement_spans.go`), named by the
  sqlc query name, or by the statement's leading keyword (`SELECT`, `INSERT`).
- Git subprocesses, through the one helper every git runner calls
  (`tracing/gitspan`), named `git <subcommand>`.
- Forge operations (`forge/spans.go`), named `forge <method>`.
- Temporal: the client calls that start, signal, query, describe or cancel a
  workflow, named `temporal <call>`, and each activity, named
  `activity <type>` (`temporal/spans.go`).

Span names are bounded operation names, never raw paths, arguments or SQL
text, so a summary groups them meaningfully. A failed span's cause is the
whole error the traced call returns, so it carries that call's own
credential redaction.

Trace files are NDJSON, one span per line. The server writes
`<ops>/traces/server.ndjson`; a runner writes `traces/runner.ndjson` under
its own storage root, which for the local runner is
`runnerlayout.LocalRunnerRoot` (`<ops>-runner`). A write that would take the
active file past 10 MB first shifts it into numbered backups
(`server.ndjson.1` ... `.9`, `run.ShiftLogBackups`) while the process runs,
so each process keeps at most 10 files; the oldest file is the only loss.

Every span is recorded, but not every span is kept: a failed span, a span of
10 ms or longer, and a span carrying an event are always kept; any other
span is kept when its span id selects 1 in 256. The policy holds for every
name, so `hashd trace summary` always states it. A kept span is handed to
the file writer through an unbounded queue: a traced call never waits on
the file, a kept span is never dropped, and a failed write is logged.

A warning or error logged through slog with a context that carries an active
span becomes an event on that span (`tracing/log_events.go`, installed by
`tracing.Install`): the span's trace line lists it under `events` with its
time, level and text, the message and attributes as the log line shows them.
The record is still logged exactly as before, and `log.Printf` lines are
unchanged. A span is written when it ends, so its events appear then. No
existing log call carries a span's context yet, so no trace line has events
until code logs that way.

`hashd trace summary [--since <duration>] [--limit <n>]` reads
`GET /traces/summary` with the same values (`api/routes_traces.go`). The
server reads its own and the local runner's trace files, active and numbered
alike (`tracing.Summarize`), and groups spans by name: count, failed count,
average and maximum duration, ordered by count, ties by name. With `since` (parsed by `duration.Parse`) it
counts only spans that ended within that duration. It returns the first
`limit` names (default 25) with the number left out, and counts the lines
that do not decode into a complete span (such as a writer's unfinished last
line) as skipped. A bad `since` or `limit` is refused with a Diagnostic
naming the flag. The read has `GET /doctor`'s permission and is not on the
internal token's allowlist. A remote runner's spans stay on its machine.

Settings > Diagnostics, on the Web and in the TUI, reads this same
`GET /traces/summary`, so all three surfaces aggregate the same files in the
one pass `tracing.Summarize` makes. Beside the per-name rows the summary
returns the counts of spans, failed spans, slow spans (1 s or longer) and
parse errors (the skipped lines); the period the counted spans cover (the
earliest start to the latest end, absent when none was counted); and when
the files were read. Its tables are:

- Latest failures: name, whole cause, duration and end of the 10 most
  recently ended failed spans, newest first, with how many more failed.
- Most common failures: every group of failed spans sharing a name and an
  identical cause, with its count and when it was last seen, most frequent
  first, ties by latest seen. Every group is listed.
- Slowest spans: name, duration, end and full trace id of the 10 longest
  spans, longest first, with how many more were counted.
- Span logs: time, level, span name and whole message of the 20 most recent
  warnings and errors recorded on spans, newest first, with how many more.

`since` narrows every figure and table alike. The rankings keep only their
shown rows while the files are read, and no cause or message is cut.

### OTLP export

Three system settings name the OTLP HTTP endpoints hashd exports its own
telemetry to: `observability.otlp.traces_endpoint`,
`observability.otlp.metrics_endpoint` and `observability.otlp.logs_endpoint`.
Each is unset by default, and an unset signal is sent nowhere: no exporter is
created for it. A value is the collector's full per-signal URL, used exactly
as written. The server reads them once at start (`config.LoadOTLPEndpointsAt`,
the same check as the settings write, so a bad stored value refuses start),
and a change applies when hashd restarts.

The trace export carries the spans the trace files keep, by the same keep
rule, with their outcome and cause, so the collector and the files agree.
The metrics export (`tracing/otlp_metrics.go`) carries per-span-name counts
and durations from every span that ends, kept by the files or not, so they
are exact rather than sampled: `hashd.span.count` and the
`hashd.span.duration` histogram (seconds), each split by `span.name` and
`outcome` (`ok` or `failed`, the trace files' words). They are cumulative
and sent once a minute and at shutdown; no Go runtime, host or library
metric is sent. The logs export (`tracing/otlp_logs.go`) carries the
process's log lines: once the logs endpoint is set, each line the process
writes to its log, `log.Printf`'s and the default slog handler's alike,
becomes one log record with the time it was written, its text as the log
shows it. The local log is written exactly as before.

The local runner exports its own traces, metrics and logs through the
server's settings: the server hands it the endpoints it loaded at start
after the credential on the child's stdin (`localrunner.Handoff`), and the
runner installs them through the same `tracing.Install`. They never travel
in the child's environment or argv, so no agent, gate command or tool the
runner launches sees them. At shutdown the server stops the local runner
first and, before its own trace flush, waits a bounded time
(`timeouts.cmd_hashd-server.shutdown_local_runner_bound`) for it to exit and
for its output to reach the server's log, so its flush and its report of
what it could not deliver are not cut off by the server's exit. Remote
runners (`hashd runner start`) export nothing; their spans stay in their
own trace files.
`OTEL_EXPORTER_OTLP_*` environment variables never enable export, redirect
it, or add headers, TLS, compression or timeout settings to it: the
exporters read none of them, post to the configured URL exactly as written,
query included, and never follow a redirect. Nor do `OTEL_METRIC_EXPORT_*`
or the SDK's other metric variables change the metrics export.

A collector that is slow or down never slows a traced call or grows the
process's memory without limit: each signal's export holds a bounded backlog
(`tracing/export_queue.go`). What cannot be delivered, because the backlog is
full, a send failed or the collector's partial success rejected it, is
dropped, never retried, and reported in the process's log: one line when
sending starts to fail, naming the signal, the endpoint and the reason, and
one line with how many items were not delivered when sending recovers or the
process shuts down. For metrics an item is one collection; collections are
cumulative, so the next delivered one carries the totals a dropped one held.
At shutdown the export stops sending early enough to write that line within
the trace-flush bound. The log export's own report lines are written to the
local log only, never exported, so a collector that fails every other send
cannot make each report cause the next. The local
trace files are
written the same whether export is on, off or failing.

## Resource monitor

`GET /diagnostics/resources/stream` (`api/resources_stream.go`) is a
server-sent events stream of what hashd's own processes on the server's
machine cost: one `event: sample` frame (`types.ResourceSample`) per second,
and the run-log stream's pings. It registers through `EventStreams()`, so it
is unspanned and ends on shutdown. It is on neither the internal token's
allowlist nor a run token's scope, so a spawned agent cannot read it.

The sampler (`server/internal/resmon`) runs inside hashd-server, with no
helper process, and only while at least one stream is open: the first stream
starts a run, and the run stops a few seconds after the last one closes
(`timeouts.api.resource_monitor_idle_grace`). A new run starts every "while
observed" figure (CPU seconds, process starts and exits, bytes read and
written, the sum of each process's peak resident bytes) from zero. Samples
are kept in memory only: no database row, no `events` row, no bus publish,
no file.

`?runner=<runner id>` streams that runner's machine instead, in the same
`sample` frames. It is refused before the stream starts
(`api.Server.resourceStreamRunner`, source `resources.stream.runner`) for an
unknown runner, the local runner (its machine is the server's, where it is the
runner group), a revoked runner, and one the caller cannot see by `GET
/runners`'s rule (`RunnerListed`), which reads as unknown. The runner samples
itself (`resmon.NewRunnerMachine`) only while the server asks, and the server
asks only while someone watches that runner: one ask loop per runner
(`resmon.Relay`, the Sampler's fan-out with an asking producer), shared by
all its streams, asks once per sample interval over the forwarding channel
(`ForwardedRead.Resources`, `api.Server.runnerResourceAsk`) and stops asking
when the last stream closes. Each ask carries the facts the runner's sampler
attributes by: its live attempts as owners, each toward its workstream's
story or the story its input names (`api.resourceOwners` for that runner),
and their projects' recorded stages. A runner's machine has the runner and
stories groups only: `server` and `temporal` are null, absent rather than
unknown. Each frame carries `runner` (`types.ResourceRunner`): connected with
the runner's own frame, its Application I/O merged by the runner; not
connected, with the row's `last_seen_at`; or connected but unreadable, with
the read's Diagnostic, the runner's own when it refused. Without its sample
every figure and `processes` are null and the collection is failing. Nothing
is persisted for a runner's figures: no row, event or bus message, no stored
response time (`pendingRequest.observation`), and no trace: the ask's reads
and the runner's answers run under `tracing.Unrecorded`, whose spans the
sampler drops. The
Resource monitor, Host and collection, Live processes and Application I/O
show the chosen machine, since they read these frames; the Resource timeline
reads the server's own memory and stays the server's machine.

`GET /diagnostics/resources/timeline?window=<5m|15m|30m|1h>`
(`api/resources_timeline.go`, `types.ResourceTimeline`) reads the monitor's
recent samples over that window ending now. The Sampler keeps the last hour
of samples in memory (`resmon` `history`), across sampling runs: each sample
adds one entry with its per-sample totals and, per group member reading, the
process's identity, group, story, peak resident bytes and the CPU, read and
write it added into its group, the same values the frame sums, plus the
process's name, read once per identity (null when unreadable). Entries older
than an hour are dropped whenever one is added or the history is read.
Reading the timeline starts no sampling run: stretches no stream watched are
gaps, null buckets, and a server restart starts the history over. The read
divides the window into 60 equal buckets, each averaging the known figures
of its samples, and lists every process identity seen in the window by CPU
time, highest first. A run's baseline measures nothing and makes nothing
unknown; any other unknown contribution (an unreadable counter, a failed
listing or attribution) makes the window total or row figure built on it
null: a collection failure nulls the figures of each process in a group it
could not measure that lived through it (created before the failed sample
and seen alive at the sample before; a final reading there, of a process
already reaped, does not count), and a process no sample could
attribute has a null group. A missing or other window is refused (`resources.timeline.window`).
Like the stream, the path is on neither the internal token's allowlist nor a
run token's scope.

There are four groups: the hashd server, Temporal, the runner and the
running stories. The first three are process trees under three roots: the
server itself, the Temporal sidecar (its pidfile, `eventbus.TemporaldPIDName`
in the runtime dir) and the local runner child (`localrunner.Supervisor`).
Each process counts with its nearest root ancestor, or with itself if it is a
root, so a process under the local runner counts with the runner, not the
server above it. The sampler's own cost counts with the hashd server group.
The `hashd start --foreground` supervisor, hashd-web and the Telegram bots
are in none of the trees and are not counted.

The stories group is every process whose cgroup (`/proc/<pid>/cgroup`) is a
procgroup launch scope, `hashd-<digest>-<launcher pid>-<n>.scope`, whose
digest is one of this install's running owners'. Membership follows each
process's own cgroup, not its ancestors': a process in such a scope counts
there even after it has left the tree it was launched in, and any other
process counts with its nearest root, whatever scope its parent is in. The
digest is one-way, so the sampler computes it for each candidate owner with
`procgroup.OwnerUnits` and matches; a scope of another install matches none,
and its process keeps its tree's group. The candidates
(`api.resourceOwners`) come from two ops roots. The server's own launches run
under its ops dir, owned by `procgroup.Owner(project, id)` for each project's
unfinished stories and active workstreams. The local runner's run under its
own storage root (`localrunner.Supervisor.Root`, the `HASHD_OPS_ROOT` it
passes to `ProbeScopes`), owned by `runnerconnect.AttemptOwner` for each of
its live assignments. A workstream counts toward its story, and an attempt
toward its workstream's story, or the story its input names when it has no
workstream. `story_count` is the number of distinct (project, story) pairs
with a process in the group. The owners are read only on a sample that finds
a hashd scope unit no earlier read matched or missed.

The server's `procgroup.ScopesEnabled` stands for the machine: the local
runner probes the same host and user. Where it is false, the stories group
and `story_count` are null, the stories' processes count with the server or
runner tree they descend from, and the totals are the three tree groups'
sums, which stay whole. Where scopes are enabled but a sample cannot read
the owners or a live process's cgroup, it cannot tell the stories' processes
from the trees': the server, runner and stories groups, `story_count` and
the totals are null for that sample, and the "while observed" figures stay
null for the rest of the run. A run takes no baseline without attribution: until a
sample succeeds, the next one is the baseline.

Every figure is nullable, and null is unknown: a group's figure is null when
any of its processes' counters could not be read, a total is null when any
group's is, and a "while observed" figure stays null for the rest of the run
once any contribution to it was unknown. None is ever written as 0 or a
partial sum. The machine name is the one host observation reports
(`runnerconnect.MachineName`).

CPU comes from each process's `/proc/<pid>/stat` (utime + stime + cutime +
cstime, summed in whole ticks) and disk I/O from its `/proc/<pid>/io`; Linux
adds every reaped child's lifetime CPU time and I/O to both. An exited
process's CPU and I/O are taken to be with its nearest measured ancestor
still alive, which gives back what was already seen of it, so a tool that
exits between samples counts once, its final CPU included. A process group
killed whole (`procgroup` cancellation) leaves its orphans to be reaped
outside the groups; that interval's CPU and I/O then read low, or unknown
when the give-back exceeds what the ancestor read. This is a limit of the
kernel's accounting, accepted by the design. Without `/proc` (anywhere but
Linux) no counter holds an exited child's CPU, so every CPU figure is null.

A process is its pid and start time. Each counter reading is kept only once
the pid is seen to still hold that start time after it; a pid that has
exited or holds another process is the listed process's exit, and its
ancestry is followed by pid and start time, so a new process at an old pid
gets neither the old one's readings nor its children's give-back.

Each frame also carries `host`, the state of the server's machine itself
(`types.ResourceHost`), read in the same sample (`resmon` `Sampler.host`)
before the processes are listed, so it stays known when listing or
attribution fails. Nothing more is kept, published or sampled for it.

- Load per CPU: the one-minute load average (gopsutil `load.AvgWithContext`,
  `Load1`) over the logical CPU count (`cpu.CountsWithContext(ctx, true)`).
- Memory, CPU and I/O pressure: the `some` line's `avg10` of
  `/proc/pressure/{memory,cpu,io}`, the percent of the last 10 s in which some
  task stalled on the resource. The figure is shown without a "none" or
  "elevated" word or a tone, which would need thresholds hashd would have to
  invent.
- Disk free: the available and total bytes of the ops root's filesystem,
  from readiness's own statfs probe (`api.Server.sharedOpsSpace`), which the
  server hands the sampler with `Sampler.SetOpsSpace`. It shares readiness's
  single statfs in flight and its 2 s bound, so a stalled filesystem leaves
  these figures unknown while the samples carry on. Readiness's 512 MiB floor
  is its own and plays no part here.
- Thermal state and the hottest temperature: gopsutil
  `sensors.TemperaturesWithContext`, each sensor judged against its own
  reported limits, hashd setting none. The state is `critical` if any sensor
  is at or above its critical limit, otherwise `high` if any is at or above
  its high limit, otherwise `normal`; with no sensor reporting a limit it is
  null, though the hottest temperature is still given while any sensor
  exists.

A figure is null, and reads "unknown", when its source cannot be read: no
such file (a kernel without pressure stall information, no sensors), a
platform gopsutil does not support, or a failed read. Any sensor that cannot
be read makes both thermal figures null, since it may be the hottest or over
its limit.

Each frame also carries `collection` (`types.ResourceCollection`), the
sampler's report on its own work in that sample (`resmon` `sampleRun.sample`,
`collected`), the Collection health card. Like the rest it is kept in memory
only, neither stored nor published.

- Status: `failing` when one of the reads that stop or cut short a sample
  failed: listing the machine's processes (`reader.processes`), a listed
  process's cgroup or the owners read inside `sampleRun.scoped`, or Temporal's
  pidfile (`Sampler.temporal`). The error is a `Diagnostic` with its cause,
  source (`resmon.sample.processes`, `.cgroup`, `.owners`, `.temporal`) and
  help; a second failure in the same sample is in its `related`. Otherwise
  `healthy`: a counter the sample could not read, or a figure the platform
  does not provide, leaves it healthy. The next sample reads afresh; the
  status is that sample's alone.
- Sample duration: from the `now` the sample starts its reads at to its
  frame, by the Sampler's own `now` clock. Every frame has it.
- Processes scanned: every process the listing returned. Processes kept: the
  ones in a hashd group (`attribute`).
- Processes not read: kept processes whose reading (`readCounters`) still
  lacks a CPU, memory, read or write counter, though the process held its pid
  through the read. One that exited during its read is not counted: its
  figures went to its reaper. Off Linux, where the CPU counter is not
  available, every kept process counts.
- Story scopes read N of M: M is the distinct scope units of this install's
  running owners that held listed processes; N, those none of whose
  processes is one not read.

A collection figure is null, and reads "unknown", when the sample did not
reach it: after a failed listing every count is unknown; after a failed
attribution the first sample's kept and not-read counts are unknown (it
takes no baseline), and the scopes are unknown in every such sample. The
scopes are also unknown without systemd user scopes or an owners source,
when there is no attribution to report on.

Each frame also carries `processes`, the live process tree
(`types.ResourceProcess`, `resmon` `processTree`), built inside the same
sample from what it already worked out: the same watch-only, in-memory
sampler and stream, with no second listing, attribution or CPU and I/O
accounting. It has one row per process reading, identified by pid and start
time, so a reused pid is a new row. A process nests by parentage under its
nearest ancestor with a row in its own group and, for a story's process, its
story and launcher, past any ancestors of another group or story between;
with none, a story's process nests under its story row and any other under
its group's root. Only the server, Temporal and runner roots are top level.
Each story's processes sit under a story row per story and launcher, beneath
the server's or the local runner's root row by which launched its scope
(`Candidate.Attempt`); without systemd user scopes there are no story rows,
and the stories' processes stay in the trees they descend from. A row's CPU
percent and read and write rates are the same per-interval values its group
sums, so a group's rows add up to its figures: a process reaped during the
sample appears once with its final interval and 0 resident bytes, and is gone
from the next frame. They are null on a run's baseline, on the first sample of a
process reached rather than started while observed, and where a counter was
not read; `cpu_seconds` is the process's
cumulative CPU. A story row's figures sum its processes', null when any is. Its `stage` is
the latest stage hashd records running for the story or its workstream
(`active_agent_invocations`, read per project through `resmon.Stages` on
every sample with a story row, since a new stage starts a new scope under the
same owner, which does not read the owners again); null where none is
recorded or the read fails.
Names are the timeline's, read once per identity (`Sampler.record`). Rows
come in pre-order, siblings by start time then pid and story rows after the
processes, so clients only lay them out. `processes` is null when the sample
could not list the processes, could not attribute them with scopes on, or
could not read Temporal's pid, and when a root that a row nests under exited
before its read (a runner or Temporal restart), rather than show that root's
processes or stories as top-level rows.

Each frame also carries `application_io` (`types.ApplicationIO`): what each
hashd operation read and wrote, how often it completed and its total wall
time. Every hashd process counts its own operations in memory from its start
(`server/internal/appio`), at the chokepoints its trace spans use but
independent of span sampling and export; nothing is persisted, published or
logged. `database` bytes are the values passed through the database interface
(`db` statement wrappers), not SQLite's page I/O; `git` bytes are each git
process's own storage I/O as the kernel accounts for it (`gitspan`), the
measure the per-process figures above use; `transcripts` and `run output`
bytes are the transcript, stage log and command console file bytes written
and served. Network bytes are not counted. The server's machine shows the
server's counters plus the local runner's (`api.Server.applicationIO`), an
operation both count summed into one row, its direction null when either
contribution is unknown. The local runner is asked over the forwarding
channel (`ForwardedRead.ApplicationIO`) only for a frame the sampler
publishes to a watcher, bounded by one sample interval; when it cannot
answer, the rows are the server's and `local_runner_error` says why.

The Web shows the stream in Settings > Diagnostics, between Server health and
Checks: the Resource monitor, then Host and collection, whose Host state and
Collection health cards `static/resource-monitor.js` fills from the same
stream. Collection health's status is the `StatusPill`, success for healthy
and danger for failing, with the error's whole text under it while failing. The browser reaches it through hashd-web's generic relay
(`sse.Relay.Handle`), so hashd-server's loopback proxy, `deploy/Caddyfile`
and `deploy/nginx.conf` route the path to hashd-web like the run-log stream.
`static/resource-monitor.js` writes each frame's figures, formatted, into
the server-rendered section in place; it keeps the stream open only while a
visible page shows the section, and the Checks form's swap keeps the section
(`hx-preserve`). After the Resource timeline, the Live processes section
(`section_settings_live_processes.templ`) shows each frame's `processes` from
the same stream: the script clones the group's server-rendered row template
for a new row id, reuses and reorders the rows by id in the frame's order,
removes the rows gone from it, and indents each by its parent chain. A row
with children collapses its descendants; the collapsed ids live in the page
and survive every frame. A null tree shows a could-not-be-read line in place
of the table until the next frame that has one. The section is kept through
the Checks swap like the monitor (`hx-preserve`). A story row's Stop is
`hashd cancel`, through the Web's story cancel action
(`POST /ui/stories/{project}/{id}/cancel`, `Handler.CancelStory`, which
reaches `POST /stories/{id}/cancel`): it is offered on every story row, and
the server's cancel route decides, so the tree reads no `available_actions`.
It asks for confirmation first, from a control cloned into the row once and
never rewritten by a frame, so an open confirm survives the updates. Success
reloads the page with the server's message in the flash toast, as the story
page's own cancel does; a refusal is the route's whole Diagnostic in the
Diagnostics panel's refusal region.
After Live processes, the Application I/O section
(`section_settings_application_io.templ`) shows each frame's
`application_io` from the same stream: the script clones the
server-rendered row template for a new (component, operation), reuses and
reorders the rows in the frame's order, and removes the rows gone from it,
so the table's scroll survives every frame. A direction the operation does
not move reads "—" and a null figure "unknown"; while `local_runner_error`
is set, a line above the table says the local runner's operations could not
be read, with that Diagnostic whole. It is kept through the Checks swap like
the monitor (`hx-preserve`).

The TUI shows it as text under the Diagnostics report, the Resource monitor
and then Host and collection's Host state and Collection health rows, a
failing collection's error whole (`diagnostic_lines`)
(`watch/dashboard.py` `DiagnosticsScreen`), read through
`server_client.stream_resources`, which decodes each frame into the
`ResourceSample` msgspec Struct with the server's own authentication. The
screen's worker holds the stream only while the screen is mounted: closing
the screen closes the stream (`ResourceStream.close`), which shuts its socket
down so a blocked read ends at once, as `SseEventSubscriber.stop` does. A
stream that ends or fails replaces the figures with "resource stream lost",
with the failure's Diagnostic under it; the TUI does not reconnect on its
own.

## Diagnostics

User-facing errors use the structured Diagnostic shape on both Go and Python
sides. Diagnostics include a clear title, optional cause, subsystem source, and
concrete next steps.

Do not introduce parallel user-visible error formats for new work.

A Go client's server response that does not decode is reported by `diagnostic.ResponseDecode` as a client/server build mismatch; a body that ended early or did not arrive in time (cut off, reset, or the client wait ran out while it was read) is reported there as a connection failure instead, and `diagnostic.AsResponseDecode` matches both as an undelivered answer whose outcome is unknown.

Whole-stage runner failures carry the originating `Diagnostic` in the existing
`RunnerWholeStageError.Diagnostic` field. Independent failures (for example a
stage refusal followed by a port fault) retain the first Diagnostic and append
the others to its optional `related` list. The shared CLI renderer expands that
list; `hashd show --details` displays it. Native TUI/Web rendering of related
failures is deferred; their REST contracts retain the list.

On a terminal the CLI colours diagnostic labels, the `-->` source line and the `|` gutter by tone (server/internal/tone); with NO_COLOR set, or when output is not a terminal, it prints plain text.

`internal/temporal/diagnosticcodec` owns the versioned ApplicationError details
codec. Whole-stage preparation/completion and runner coordination encode there;
cycle, outer-run and resolve consumers decode there. Diagnostic content and
runner-loss control evidence are separate envelope fields. Application types,
retryability, delays, cancellation and ownership controls keep their existing
semantics. `RunnerFailureDetails` and bare credential Diagnostics are legacy
read formats, not new runner writers. Missing Diagnostics on migrated failure
families are explicit `hashd.untyped_failure` bugs; malformed versioned details
are `hashd.diagnostic_encoding` bugs. Neither silently degrades to a generic
stage failure. Other activity families migrate incrementally.

Reuse `Diagnostic` for common content, including standing records (`fsm.CurrentError`). Preserve the distinct recorded `detail` and `explanation`; captured `output_tail`, advice in `help`, and supporting `facts` are typed fields. Extend this construction path instead of inventing a parallel error type or teaching a client to search `data`.

Standing records and event diagnostics share the family adapters in `server/internal/api/current_errors.go` / `current_error_diagnostic.go`; clients render typed content and use `available_actions` for controls (recorded help is advice, not permission).

Provider context-rejection forms belong in the shared classifier for every agent, not a single agent branch. Agent-created implement commits return to the ordinary artifact/test/review/commit path; never teach downstream stages to bypass guards for a clean, committed worktree.

### Planner Temporal failures

Planning route/refine and edit attempts use the same Diagnostic details codec.
The planner's existing application-error types still control timeout,
retryability, ownership loss and the REQS write interval. Prelaunch readers
retain their semantic type filter; scope-judge reads also accept whole-stage
codec failures. Historical bare prelaunch/scope-judge details remain readable.
An absent Diagnostic at these migrated boundaries is an explicit untyped bug;
a malformed versioned payload is a transport bug.

The workflow carries the decoded Diagnostic into `PlanningFailureInput` or
`EditFailureInput`, alongside the legacy `Reason` projection. PM finalization
writes it unchanged to the canonical operation record; Arc source edits also
keep it in their existing `edit_diagnostic`. Domain hard failures and exhausted
validation preserve every supplied Diagnostic, with independent siblings in
`related`. Their workflow success/error and retry semantics do not change.
Failure arguments and attempt results use the shared numeric-preserving JSON
decoder, so integer evidence cannot round during the second activity hop.

Recovery context appends registered story retry/edit/show templates. Arc
review recovery points at the story because its edit is made again from the
proposal's review. This does not enable native TUI/Web action dispatch.
Historical finalization arguments without a Diagnostic retain the Reason-based
record path. Agent-authored refusal text, section-entry/timeout compensation
and success-finalizer lost-result controls are remaining incremental migrations;
they are not claimed as covered by this planner carrier batch.

### Archive failure transport

An archive's stopping outcome carries the shared runner error shape as
`RunnerArchiveStop.Failure`; its originating Diagnostic survives ordinary
failures as well as story-link, credential and prelaunch refusals. Historical
text and refusal-specific fields remain readable. New failure writers use the
Diagnostic; native cancellation retains its existing control details.

The archive workflow uses the shared versioned Temporal codec. Archive retry
class, captured-output reference and the already-recorded marker are separate
metadata, never inferred from the Diagnostic's title. Historical detail and
marker layouts remain readers. A stop that could not be written travels in a
second control slot for admission release to retry; malformed in-flight details
produce a transport Diagnostic rather than a generic replacement.

`MergeStopParams.Diagnostic` is authoritative when present. The record writer
stores it under the existing canonical `diagnostic` key; row identity, archive
retry class and retirement metadata remain outside it. Existing archive output
links/help are added without overwriting source fields. Other merge stops and
historical arguments keep the flat path. Archive recognition uses its existing
class metadata, so preserving the source title does not change retry eligibility
or retirement. Recovery adds the catalogue's fixed `merge` command template.
No schema migration or native TUI/Web action dispatch is involved.

Archive updates SPEC on the branch the work landed on (the merge's base branch) and REQS on the REQS repository's default branch: the repo's `default_branch` in `project_repos`, or the project's `default_branch` when the project has a single repository or the repo sets none. The server resolves the REQS branch once (`archiveRequirementsTarget`) and sends the runner the branch together with where it came from. When origin lacks the branch the archive asks for, the archive fails deterministically with a typed Diagnostic that names the repository, the branch, its source (the repo's `default_branch`, the project's `default_branch`, or the work's target branch) and the setting to change, with the `hashd` command that changes it.

`mergeflow.runArchiveWorkstream` finishes the archive locally before it
delivers documentation. Under the `merge-archive-prepare-first` /
`run-archive-prepare-first` pins, `ArchivePhasePrepare` generates and
checkpoints SPEC (`SpecPrepared`, without committing it) outside the merge and
artifact locks before chute admission when every documentation destination has
completed M032; the locked pass then runs `ArchivePhaseWhole`, which reuses the
checkpointed SPEC preparation when valid (or generates SPEC itself when none is
prepared), burns REQS, commits each registered destination, and runs
`archiveRepo.prepare` on it (replaying cleanly onto a moved destination, local
or remote), where a conflicting prepared commit is discarded and regenerated
inside the lock (once per destination, stopping with
`documentationConflictedTwice` on a second conflict). `completeLocally` then
records the burn,
finalizes the story, removes the implementation worktree, clears the
current-workstream state and retains the streams. Each step is checkpointed
in the archive state (`archive_workspace.go`), with `Complete` last; once any
is, a replay skips preparation and regeneration and resumes them. Delivery
(`archiveRepo.publish`) follows, on the first run as on a completed archive's
deferred publication. A completed archive owes every destination that is
neither published nor delivered locally, so its replay delivers only that.
The target observation and documentation verdict follow each outcome
(`archive_verdict.go`). A delivery failure returns its Diagnostic and keeps
the prepared worktrees, commit records and refs. The `completed` archive
event is recorded only after delivery, so an outstanding publication stays
an archive-failure stop (WF.md, **Unfinished archive**).

### Resolve and Arc failure transport

Resolve runner stops carry the shared whole-stage failure shape. New failures
use its originating Diagnostic; legacy text and credential fields remain
readable. Publication-unrecorded, cancellation and recovery-failed flags retain
their historical priority. Native cancellation keeps its control details.
Recovery step names live in the versioned Temporal envelope's resolve metadata;
historical string details and timeout/checkpoint evidence remain readers.

The resolve workflow hands the complete Diagnostic to runner compensation next
to the historical text projection. The rollback snapshots it before side
effects and records it canonically in the operation result. Restoration notes
and an established verification failure remain visible as related context;
recovery, publication and already-recorded FIX controls remain separate from
source data. Existing ownership checks still decide whether compensation can
act. Successful handoffs/publication records are not displaced by crash rows.

Arc planning's unrecorded failures and decision apply faults use the same
versioned activity codec, retaining bare-Diagnostic readers for old histories.
Record inputs and refusal outcomes use the number-safe JSON decoder. Missing
source content becomes an explicit untyped bug; malformed details become a
transport bug. Native timeouts retain their authored timeout diagnostics, and
activity retry, cancellation, transaction and ownership fences are unchanged.

Arc failure, decision and source-edit records have dedicated Diagnostic columns.
One validated, number-safe reader serves the effective operation, its history
and story CurrentErrors. A present invalid Diagnostic logs ERROR with the
attempt/field identity and is omitted from each surface; independent records
remain readable. The reader never repairs the stored value or invents a fallback.

CurrentErrors selects the effective attempt resolved by the existing Arc rule.
Failed planning stands while the operation holds the story. At proposal_ready,
decision and edit failures stand independently; applying keeps its decision
fault. An approved operation's decision failure can still explain an owed REQS
write after the story leaves arc_proposal. Queued/planning/editing/needs_input,
cancelled and discarded attempts contribute no old failure. A failed revision
replaces the target's errors; cancelling the revision restores the target's
records under the same effective-attempt rule. History keeps all valid records.

These rows use the existing operation_failed kind with independent arc_proposal,
arc_decision and arc_edit operation identities. Their standing identity names
the stored attempt, column and phase generation, never source wording/data.
They have no fabricated event id and are served whole: the bounded event path
has an event hydration route, while these columns do not. Alerting uses the
existing operation rule (only while the story awaits the operator); detail
reads still retain evidence while work runs or after terminal settlement.

Plain `hashd show` receives the title and recorded recovery steps through the
normal CurrentError renderer. `--details` expands the complete record already
served; `--json` retains exact numeric evidence in both current and dedicated
Arc fields. Decision and edit records with identical wording still reopen at
separate indices. The two existing Arc matrix rows now enforce these surfaces.
No new persistence schema, endpoint, command or native TUI/Web action is added.

### Proposal continuation failures

Arc automatic approval carries service failures through the shared versioned
Temporal codec, then records the source Diagnostic after the existing retries
are exhausted. Recovery help is appended to a copied source. Bare legacy errors
become explicit untyped failures; malformed typed details remain transport
failures. Native timeouts keep their authored policy report. Pre-existing
ApplicationErrors retain policy/details, and native cancellation stays a control;
an authored Diagnostic with a nested cancellation keeps that cancellation as
evidence rather than bypassing the fenced writer. Refusal outcomes preserve exact
numbers through their enclosing JSON decoder.

The policy failure writer uses the same activity codec. If recording also fails,
the workflow returns the original Diagnostic with the write fault as related
content; the write error's native control signal is retained. A moved ownership
fence still writes nothing and returns the existing empty phase.

Plan-split stage failures use the same activity codec and retain the single-shot
policy. Stage failures and automatic acceptance refusals store the original
Diagnostic under the existing operation_result diagnostic key; flat fields are
only its live-notification projection. The plan-split operation envelope still
owns retirement. A failed automatic acceptance does not undo the stored proposal
or turn it into a retried planning attempt. Success continues to retire older
failure records. The existing best-effort logging policy for event-write failures
is unchanged; converting that write/continuation boundary remains separate work.

The shared matrix covers automatic approval exhaustion with the actual fenced
writer, plan-split stage failure, and acceptance refusal after the proposal is
stored. All reach SQLite, CurrentError and CLI. No schema or command change is
involved. Arc child-release carriers are described below.

### Size-offer continuation failures

A completed planning/edit result remains successful when taking its size offer
fails. The take and its record stay separate activities: retrying the writer
never repeats an action that may have consumed the offer. Infrastructure errors
still get three attempts; existing ApplicationError policy and native controls
remain authoritative. Retry errors use the shared Temporal Diagnostic codec.
The last attempt returns its source Diagnostic as outcome data, with exact
numeric evidence preserved by the enclosing outcome decoder.

An Arc request that reserved the offer but failed, was unconfirmed, or was
cancelled is a failed outcome, not a success sweep. Its reservation still means
"do not retry the take". Its original Diagnostic is stored under the canonical
operation-result member; the reservation message is separate context. Ordinary
success retains the success retirement marker. Old activity results without the
Diagnostic field retain their existing flat-field projection.

A take activity that ends before the final attempt (for example, a typed
non-retryable refusal) now reaches the same record path. A workflow version
marker keeps old histories on their original logging-only path. Native
cancellation still exits without scheduling that record. Missing source details
become an explicit untyped failure, malformed details a transport failure.
Failure Data cannot change the record's operation or outcome.

Record activity errors also use the shared codec. Exhausted record writes still
log without failing the already-completed planning/edit workflow; durable
compensation for those failed writes remains separate work. Three matrix rows
pin exhaustion, early refusal and the taken-but-unconfirmed outcome through
CurrentError and normal/expanded CLI views. No schema or public interface changes.

### Arc child-release Diagnostics

The shared stranded-pending walk retains each unmoved child's originating error.
Summary callers still get their sorted failed-ID list through the existing API
wrapper; the Arc release service captures complete Diagnostics for those children
and for proven inline/background dispatch refusals. Scheduling, refusal polarity,
parent approval and the rule that a retry moves only still-pending children stay
unchanged. A missing source is an explicit untyped failure.

The approved operation stores each child's Diagnostic alongside its release
status in child_story_ids. A repeated release retains an earlier failure while
the child still stands failed; a later released, waiting or supervised-draft
verdict clears it. Legacy error-only records remain readable without guessing a
Diagnostic from their text. Child links still resolve by number in the operation's
project, and the existing compare-and-swap fence owns the write. No SQL migration
or history rewrite is needed for the additive JSON member.

A later pass-level refusal does not replace a child's recorded failure unless
that child has a new failure or a clearing verdict. New workflows collect release
results in one activity and record them in another: Temporal history retains the
collected result before a record write retries, so a child already moved to
draft_failed cannot lose its source when the write first fails. The
arc-child-release-record-split version marker preserves the combined activity
command for pre-existing histories; those retain their old retry behavior.

Child release outcomes and the enclosing Temporal workflow result preserve exact
numbers. Release-record faults use the shared error codec and retain all collected
child/pass failures as related evidence; writer cancellation and retry policy
remain native controls. A release failure never rolls back an approved Arc.
The workflow's terminal release error carries typed details instead of only text.

CurrentError projects each failed child Diagnostic from the effective approved
operation, with a distinct identity keyed by operation row and child key. An
optional CurrentError record_id keeps those dedicated records distinct through
REST and CLI indexing even when two children failed with identical wording. The
stored release verdict remains authoritative until the next release write.
Historical operations stay in history, and the existing operation alert rules
suppress notifications while work is running or the parent is terminal. The
child API also retains an error-text display projection for the existing TUI/Web
child views; no consumer rebuilds the canonical Diagnostic from that projection.

Malformed stored Diagnostics log ERROR and omit only that release record while
keeping child identity and valid siblings. Writers use the strict decoder and
refuse to rewrite corrupt records. Whole Diagnostics power normal and expanded
CLI errors, including registered recovery commands. The worker's restart advice
uses a fixed command template validated against Cobra. The child's separate
planning-dispatch failure record uses the boundary described below.

### Planning-dispatch failure records

A `draft_failed` story retains its own standing error and retry, edit and close
actions. It does not gate new planning requests for other stories in the project.

The dependency handoff records the originating Diagnostic on the child as a
story-scoped planning operation_result. Its title, code, cause, evidence, related
failures and registered recovery steps survive through CurrentError and CLI
details. The dispatch verdict is appended as a fact on a copy of the source;
it does not replace the source's title or infer control from the message.

The existing markers still own control: DispatchRefusedError proves no planner
started and allows the inspected child's CAS transition to draft_failed;
PlanningAlreadyRunningError records no failure; an unconfirmed start leaves the
child where it is and records the uncertainty. A dispatch context that expired
does not prevent the separately bounded failure write. The existing ownership
fence, content preservation and fail-alive liveness probes remain authoritative.

FailPlanningStory also serves the stale-planning sweep. That origin now authors
the planning.timeout Diagnostic and uses the registered story-retry template.
The code classifies the sweep's existing timeout verdict; it does not establish
workflow closure or change the no-client/liveness-probe policy.

OperationResultEvent.WithDiagnostic shares the projection already used by PM:
the complete Diagnostic is nested under diagnostic, and flat fields serve
existing live-frame readers. The surrounding operation, outcome and identity
remain outside source Data so a source cannot change selection or retirement.
RecordOperationResult freezes the payload before publishing it. Historical
column-only operation rows keep their existing read path; no migration or
native TUI/Web action behavior is added.

Record-write compensation is unchanged: a failed state CAS returns an error,
while failed emissions after a committed state change log warnings. An
unconfirmed dispatch record also retains its existing best-effort write policy.
This migration preserves the successful record boundary; it does not make
those writes atomic with state or add retries after an exhausted write. That
would require a separate compensation-policy decision.

### Durable Diagnostics

An existing `runs.data.diagnostic` is the originating Diagnostic, not a source
of three strings for a replacement. The run's `CurrentError` preserves its
source, code, cause, data, output, facts, related errors and recovery-template
associations. Run identity, standing kind and timestamps stay on the surrounding
record. Column-only historical rows retain their existing projection.

A human-gate park writes its run row before transitioning the workstream. If
that transition did not land, its recorded advice is inapplicable: the read
projection withholds both help and associated next-step metadata, recursively
through related errors. It does not modify the durable original. Once the
workstream stands at the gate, the original Diagnostic is served whole.

A present but invalid stored Diagnostic logs an ERROR with its run ID and is
omitted from that read. It does not become a synthesized error, use an older
event as a substitute, or trigger a repair. This is separate from malformed
in-flight codec payloads, which report the transport Diagnostic above.

The `run_failed` and `operation_result` emitters reject unencodable payloads
with `hashd.diagnostic_encoding` before inserting or returning a publisher.
They never record a partial failure by dropping caller data. Transaction owners
receive the error through their existing return paths; commit, ownership and
post-commit publication rules are unchanged. Existing best-effort callers keep
their logging policy and do not gain transaction guarantees from the emitter.

The shared failure matrix includes the real test-gate report and park writer,
SQLite, the detail/list/snapshot reads, and `hashd show`. Its failed-transition
and invalid-record rows pin advice withholding and omission. A storage-shape
table covers all Diagnostic fields and exact integer metadata once; emitter
tables cover encoding rejection, rollback and publication once per boundary.

### Recovery command templates

The failure catalogue's `internal/failure/next_steps.go` owns registered CLI
command templates. Each key is its CLI form, for example
`forge login --host {host} [--scope {scope}]`. Command paths and flag names are
fixed; placeholders supply values only. Different command paths are separate
templates. An optional segment omits its entire fixed flag when its named value
is absent. A missing required value displays a quoted `<parameter>` for the
operator to fill in; it is not a dispatchable action. Values never contain
credentials. Secret commands read standard input, a terminal prompt that shows
one '*' per character typed, or a file.

Error sites supply a template key and named values to
`diagnostic.WithNextSteps`. The catalogue generates shell-quoted commands and
correction wording; ordinary explanatory help remains prose. The Cobra
contract table validates every template against the actual command path,
flags, argument arity and value types without running command handlers.
Backend credential-key interpretation remains in `forge.LoginNextStep`; its
legacy `LoginCommand` projection uses the same template renderer.

`Diagnostic.Data.next_steps` stores the ordered invocations. The additive
`next_step_help` array associates each invocation with its generated fallback
entry in `Diagnostic.Help`. Repeated `WithNextSteps` calls append both arrays;
older invocations without associations receive empty association entries.
The CLI consumes associated steps as structured command/description columns in
text and JSON. A recorded retry with an explicit project suppresses its
state-derived implicit retry only in that same displayed project. The explicit
command stays on display; other projects and targets remain distinct. It matches whole fallback entries, never parses their command
text. This survives help trimming, deduplication and reordering. An entry that
a read adapter replaces or withholds cannot reappear from the metadata. Legacy
entries without associations keep the existing prose path. Invalid metadata
produces an explicit hashd-bug message alongside the preserved advice.

An error states how its own steps relate with `diagnostic.WithStepChoice`
(the next step in order; several commands make it a choice) and
`diagnostic.WithNotedStep` (one command with a note specific to this error;
`diagnostic.WithShownChoice` for a choice whose Help entries the error writes
itself, such as a whole piped command the catalogue cannot express).
They record the parallel `next_step_group` (step number, 0 outside the
relation; alternatives share one) and `next_step_note` arrays, kept aligned,
filtered and validated with `next_step_help`; the catalogue is unchanged.
`Diagnostic.HelpSteps` reads them by whole Help entry. The Go terminal
renderer numbers steps in order, puts each alternative after "or" and a note
after its command; a single step that is a choice is unnumbered, and prose
entries and records without a relation stay bullets. The Python CLI
(`format_diagnostic`) and the TUI (`diagnostic_lines`) render the same layout
from the same fields through `hashd_client.diagnostic.Diagnostic.help_steps`,
and the Web Diagnostic component (`diagnosticBodyWith`) through
`view.Diagnostic.RecordHelpSteps` in the module-isolated `web/internal/view`,
where prose keeps its arrow row and a withheld record or its whole-record line
renders as before. Each reader matches whole Help entries as the Go reader
does and reports misaligned arrays as a hashd-bug entry; the failure matrix's
`clone-ceiling` row keeps the three readers in step. `hashd show` and the
workstream snapshot keep each record's relation for its own commands
(`failure.OfferedStep` `number`, `or`, `note`, numbered per record and never
deduplicated into another record's steps) and list state-derived steps outside
it.

TUI/Web native actions remain deferred: both render the generated prose under
the recorded relation. Advice does not grant execution permission; future action
adapters must still collect missing input and apply the normal endpoint and
FSM guards. This is additive metadata, with no storage migration or changes to
failure classification, retries or cancellation.

### Diagnostic regression ratchet

The production-Go guard in `internal/diagnostic/ratchet_test.go` rejects new
recognized error-flattening, filtered-Diagnostic and handwritten command-help
sites. Its legacy inventory is a multiset of exact expression fingerprints;
line shifts do not affect identity, while an additional identical occurrence
still counts as new. Removed sites must be pruned so their old allowances
cannot admit a regression. Pruning never adds candidates to the inventory.

The guard enforces by default. `ci-local.sh` forces enforcement and clears audit
and maintenance overrides inherited from the shell. Local report mode remains
available for investigation. Exact reviewed control carriers live separately
with a rationale and their existing behavior test; `RunnerStoreBusy` retains
its SQLite-code/assignment-wait semantics. No blanket exception covers a type,
function or package. See `tests/fixtures/failures/README.md` for the maintenance
commands and scope limits. This syntax guard supplements the failure matrix;
it does not claim interprocedural analysis or scan Python/templ.

### Diagnostic records

`fsm.CurrentError` embeds `diagnostic.Diagnostic`; the existing flat wire names
remain. `detail` is the recorded reason, while `explanation` can carry a distinct
underlying report. Both survive normalization. `help` is recorded advice,
`facts` contains server-composed supporting evidence, and `output_tail` retains
captured output separately. The optional `output_transcript_id` reuses the
existing transcript record; it is neither a copied blob nor a URL. Clients
construct links using their project context. An invalid reference or failed
capture is explicit evidence status, never an empty successful lookup. Merge
failures record on the same terms: the merge stop and the `system_error` row
both carry `output_transcript_id` for the `merge_output` record holding that
failure's capture whole, and both carry in `help` the read that serves it --
`GET /transcripts/{id}`, or the run-pinned run-transcript route on the
post-rebase leg, which is the one that holds a run and writes no stop row.

The family constructors and `normalizeCurrentError` in `internal/api` own
historical payload interpretation. Known aliases are accepted at that boundary;
unknown raw metadata remains in `data`. Review/clarification/run identities use
the existing recorded IDs, without fabricating identities for legacy baseline
strings. `operation`/`outcome` are populated only for operation-result records;
run `failure_kind`, `http_status` and `attempts` do not classify review severity.
`current_errors` versus `current_notices` remains the authoritative fault/notice
split. Full `GET /events/{id}` reads add an optional `diagnostic` through the same
adapter and retain the durable event fields. Snapshot reads apply their existing
presentation bounds; explicit event reads retain full stored content. A failed
full read must be shown as a failure, with any cached excerpt identified as such.

| Producer family | Durable authority | Current selection | Rendering |
|---|---|---|---|
| Review findings | Review decision, findings, review/run/microcommit IDs | Latest applicable review and FSM gate | Dedicated review surfaces; normalized standing content |
| Clarifications | Question, context, urgency, answer state | Pending blocking clarification and FSM state | Existing answer controls; normalized content |
| Provision/baseline failures | Workstream provisioning fields | Provisioning FSM state | Existing dedicated views; normalized content |
| Run/stage/deadline failures | Run row and failure events; transcript evidence | Current run and FSM; existing timeout-row dedupe | Dedicated run view; typed standing diagnostic |
| Operation outcomes | `EmitOperationResult` event and existing evidence | Shared per-operation selection and retirement rules | Existing operation-record panels and standing lists |
| Story operation outcomes | Planning/edit/split events | Story-scoped existing selector | Story faults; linked-workstream composition stays unchanged |
| Synchronous refusals | `diagnostic.New/Errorf` through `apiErrForDiag` | Request outcome, not automatically a standing record | Existing Huma `errors[].value` Diagnostic |

A view that renders standing records presents one command list, not two. `hashd
show` composes it in `server/internal/cli` (`composeNextSteps`): each record's
recorded `help` first, in record order, then the state-derived next steps. It
reads every record the view holds, including ones a section's default listing
leaves under its overflow footer — a display cap on rows is not a cap on the
commands an operator is offered. A command the records already offered is not
repeated by the state-derived half; matching is on the command text alone, so
the description the record recorded is the one that stands, because it knows
why this entity needs the command. Recorded entries are never reworded,
reordered within their record, or dropped for length — a deadline raise
command, an account usage limit and an agent re-authentication step are what
the operator types. This is what puts recorded help on the view an operator
lands on: `--details` expands whole records, it is not where the command is
found. Composition adds advice, never a verb — availability stays with the FSM
`available_actions` guards. While work is in flight the records' help is not
offered at all: a record is the last attempt's outcome and nothing retires it
at dispatch, so its command is the operation already running. For a workstream
that is the snapshot's `work_in_flight`, the one answer `hashd show`
(`workstreamWorkInFlight`), Telegram `/show`, the TUI details panel and the web
workstream page all read, served as `steps_withheld`. It follows `runtime_status`
after the waits are read (`server/internal/api/story_status.go`): running or
waiting -- so work queued for a runner slot over an idle story, a merge waiting
for its turn or for the forge, and a run waiting for its runner withhold the
steps -- or the stage's own workflow
open -- the merge at `merging`, and at `pr_open`/`pr_approved` for a PR-mode
merge leg (`mergeflow.MergeBegin` returns there without moving to `merging`),
the resolve at `resolving` -- by the activity providers `runtime_status` uses
(`workstreamWorkInFlight` in `server/internal/api`). The stage alone decides
nothing: at `merging` a leftover run claim reads `interrupted` over a live merge
and a merge that has stopped reads `interrupted` too, and only the merge
workflow tells them apart. A probe that cannot answer counts as in flight; at
`merging`/`resolving` with no run claim `runtime_status` needs that same probe,
and its failure answers the whole snapshot 503, as any unanswerable activity
read does. For
a story the rule is its own drafting and editing stages and, for the records
its linked workstream contributed, that workstream's `work_in_flight`; the TUI
story header and the web story Overview apply the story half. `running` here
is the publish-inclusive `runtime_status`, used deliberately for this advice
rather than the publish-excluding value that gates operator verbs: a push
record's `hashd pr push <ws>` must not be offered while that push runs. In
flight, the retry pair `hashd show` derives from a request_changes verdict is
withheld with the records, since it is the run itself. The records still
render, `--details` still expands their help, and a withheld list does not
claim the record recorded none. Every record row keeps its whole-record read,
below. The TUI details panel additionally leaves a merge or AI-resolve record
out over its own stage, so its merge banner never reports the previous stop as
the current one.

The record rows those commands come from are honest about being rows. Two
things a row can be silent about, both of which read on screen as "there is
nothing more here": a record that recorded no `help`, or whose `help` is
withheld while its work is in flight, contributes no command to the composed
list, and the row prints the recorded reason while the record may also carry an
explanation, supporting facts, a cause chain and a captured output tail — the
blocks `--details` adds. Where either is true the row names the existing read
of the whole record — `hashd show` with `--details`, against the record's own
entity — adding no second pointer for withheld help where a partial notice on
that row already names it, saying "No recorded next steps" only for a record
that recorded none and saying nothing about help it withholds. Every surface names
the project: `hashd show <id> --project <name> --details`. `hashd show` numbers
its own rows, so its footer adds the record's own number, `--details=N`. Every
other surface — the TUI, the Telegram bot, the web pages — selects and
withholds rows of its own, so that number is not something it can compute; it
emits bare `--details`, which expands every record. The project is named
because an omitted one resolves through the flag, then `HASHD_PROJECT`, then the local current project
(`cli.resolveProjectContext`) — which against a remote server is nothing at
all, and on a local one is whatever that shell last selected. That is a read
of that record, not advice about the failure, so nothing is invented and
nothing points at a path on the server's filesystem that a remote operator
could not open. The statement is identical under Errors, Awaiting Human and
Notices — a record that is not a fault is as capable of being half-shown as one
that is — and it neither caps anything nor moves a notice into the error count.

CLI/TUI/web/Telegram share diagnostic meaning, while escaping, layout and
transport-specific summaries remain presentation concerns. Python's msgspec
`CurrentError` shares its common fields with `Diagnostic`; it is the mechanical
counterpart of the generated Pydantic model for snapshots that cannot contain
Pydantic values. Web standing cards reuse the diagnostic body renderer. The
legacy story CLI JSON's composed `diagnostic.explanation` remains a presentation
of typed content, not another payload interpreter.

Supporting facts come from recorded fields, independently of authored prose.
Do not suppress them by matching words or commit abbreviations in detail: a
client may display only part of that text. This leaves one evidence formatter
and keeps facts available even when a presentation summary omits the sentence.

Workstream command controls consume the server rows built by
`workstreamOperatorActions` and `withRunAvailability`. TUI's footer and key
acceptance share `_operator_bindings`; Web's verb bar and embedded forms share
`WorkstreamVerbs`; CLI prints each endpoint row once, with its label and note.
At `final_review_with_concerns`, the proceed decisions are **Merge anyway**
(the existing merge, despite the concerns, only with a current final review and
normal merge availability), **Reject** (carry the concerns into a FIX), and
**Approve** whenever a final review is recorded and no other work runs on the
story (`dismissedConcernsApproveAvailability`). Approve fires
`final_review_approve` and dispatches a run continuation carrying the approved
review (`WorkstreamRunInput.ApprovedFinalReviewID`), which enters the merge gate
as an approving final review does, with no fix commit and no second
final-review agent call. While any finding of that review is open (no ruling
`hashd workstream acknowledge <story> <review>#F<n>` records covers it), the row
carries `confirm`, the server's question naming the count, and the endpoint
refuses a request without `confirm_findings` with one Diagnostic
(`approve.findings_unconfirmed`) stating the count, naming every open finding,
and leading with `hashd approve <story> -y`. A confirmed approve resolves one
`approve` ruling per finding still open before anything is written, and its
dispatched continuation carries them (`WorkstreamRunInput.ApprovedFinalReviewRulings`)
and records them through `runflow.AppendRulings` as its first write, before
provisioning, cycles or gates can end it -- so the approving author and
feedback survive a handler that exits or fails after the dispatch and a run
that never reaches its merge gate; a recording that exhausts its retries ends
the run before any work and reports a failed final-review outcome carrying
the whole Diagnostic, whose help finishes the approval by hand -- and never
in the transition's write.
The server withholds Go and Go anyway with the reason and refuses either run
command before dispatch; neither means re-run final review. Clients render these
server decisions and labels.

Internal FSM transitions such as `await_review` from `ready_to_merge` do not
independently advertise operator actions; `start_impl` does not independently
advertise Run, and `address_concerns` does not independently advertise Reject.

| Operator control | Server row | Dispatch |
|---|---|---|
| Go (`G`) | `run`; at a merge-ready or PR state with no pipeline-forward action, refused (`dispatch.run.no_pipeline_forward`) unless dispatched with `--run-anyway` or carrying a clarification answer (`clarificationAnswerResumesBoundFix`) | `POST /workstreams/{id}/run` |
| Go anyway (`!`) | `run_anyway`: provisioning baseline failures or unparsed baseline; all-baseline `merge_test_failed` (other merge-gate failures retain an unavailable refusal row); requires Go prerequisites and a pipeline-forward action | same route with `run_anyway` |
| Answer (`a`) | `answer` | `POST /workstreams/{id}/answer` |
| Approve at `final_review_with_concerns` | `approve`: offered whenever a final review is recorded and no other work runs on the story; with findings open the row carries `confirm` and the request needs `confirm_findings`, recording an `approve` ruling per open finding; the optional body's `feedback` is each ruling's reason whole, and the same feedback is appended to the workstream's directives before the signal or dispatch at the gates that resume per-commit work, refused wherever it has nothing to attach to | `POST /workstreams/{id}/approve` -- `final_review_approve` (`final_review_with_concerns` -> `ready_to_merge`, with its `state_changed` row), then a run continuation through `dispatchWorkstreamRunWithTransitional` (transitional `approving`) carrying the approved review; a dispatch that definitely did not start restores the park through `final_review_concerns` |
| Feedback (`E`) | `feedback`: a state-table verb — guard-less self-loop rows in every stage an agent can still run for the workstream (`provisioning` through `pr_approved`), accepted while work runs; no row at `merged`, `closed` or `closed_no_changes`, which refuse it with the workstream's position | `POST /workstreams/{id}/feedback` |
| Edit microcommit (`e`) | `edit_commit` | existing microcommit edit route |
| Skip microcommit (`S`) | `skip` | `POST /workstreams/{id}/skip` |
| AI Resolve (Web), ai-resolve (TUI) (`i`) | `start_resolve` / `rebase_resolve` | respective merge/rebase resolution route |
| Close (`X`) | `close` | abandon the linked story through its close route |
| Open (`hashd open`) | `reopen` | `POST /workstreams/{id}/open` — on the plain workstream path moves `closed` / `closed_no_changes` -> `active` through `fsm.TransitionWorkstream` (`fsm.TransitionWorkstreamReopen`), keeping the recorded worktree column unchanged, clearing close metadata, advancing command generation, retiring parked runs, and recording `state_changed` in one write without creating, inspecting or reusing a server checkout; on an `abandoned` story ID restores the story through `fsm.TransitionStory` (`reopen`) and, when a retained closed workstream owns the story (`GetWorkstreamForProjectStory`), admits execution (`open`), verifies/restores the branch at the recorded revision without fetching, checks staleness (creating, inspecting and reusing no server checkout for an unassigned story), and atomically runs `fsm.TransitionWorkstreamReopen` + `LockStoryToWorkstream` with `story_changed` and `state_changed` |
| Rework (standing PR closed decision) | `reject` | existing reject route: append a FIX with guidance, then continue on the existing branch |
| Close the story (standing PR closed decision) | `close_by_person` | existing story close route with a reference and reason |
| Abandon (standing PR closed decision) | `close` | existing story close route |
| Replan / Reset (standing PR closed decision) | `replan` / `reset` | existing replan and reset routes: retire the decision and remove the closed PR from the workstream, then restart the plan |

While the current PR watch's closed-PR condition stands, Rework, Close the story,
Abandon, Replan and Reset are the only available decisions, subject to their ordinary
admission guards. Replan and Reset ask nothing of the forge there: the close is
already recorded, so each retires the decision and clears the workstream's PR link before
it touches the code or the plan, and the PR step opens a new PR from the same branch.
Close the story requires a reference (`--ref`) and a reason and records `closed_by_person`.
Rework requires guidance and uses the existing transactional FIX append and
continuation dispatcher; it preserves the branch and carries the complete
guidance into implementation input. It does not reopen the PR. The accepted
FIX or close retires the standing condition in its transaction while retaining
the historical closure evidence and snapshot used to deduplicate forge endings.
Outside that context, ordinary reject and story close applicability is unchanged.

Availability permits an attempt: required inputs, credentials, live repository
checks and a race after the read may still refuse it. Tests vary server rows
across every canonical state independently of client display facts, and compare
actual endpoint acceptance with rows under valid test fixtures.
The workstream footer wraps instead of dropping accepted keys. Its rendered
lines are checked at terminal widths of 80, 120 and 160 columns. Close admission
checks the story's abandon edge as well as any required workstream teardown;
it can abandon an eligible story whose workstream is already terminal.

Normalization does not change visibility. One existing disagreement remains:
during a merge retry (merging/resolving or the TUI's live merge ladder), the TUI
withholds the previous merge outcome while server standing lists retain it until
replacement/retirement. The TUI similarly withholds an AI-resolution outcome
while resolving. Other operation records remain visible. After a merge completes, a TUI refresh may likewise lag
the new server record. Unifying that supported journey requires a separate
visibility decision; no lifecycle or suppression rule is added here. The TUI
uses one operation-only selection path for its two panels; other families
keep dedicated rendering. STORY-0060 owns commit-failure evidence persistence,
applicability and prompt-time resolution. This normalization adds neither a
second evidence store nor a retry loader.

PM operation results that already have a Diagnostic store it whole in the
existing event data. Their flat title/detail/help fields remain the legacy
live-frame projection. Standing operation rows read the canonical value without
reconstructing its source, code, cause, data, related failures or template
associations. Retirement and classification continue to read the event envelope,
not similarly named fields in the Diagnostic's data.

The originating source is no longer an operation-family tag on canonical rows.
CLI full-record hydration, TUI record selection and Web partial-record disclosure
also recognize the existing operation standing kinds. Legacy source-tagged rows
still work. Existing summary bounds remain; explicit event reads carry the whole
Diagnostic. A shared decoder handles both run and operation-event records: an
absent canonical member selects the legacy path, while a present malformed member
logs ERROR and omits the record without fallback or repair.

### Git subprocess failure reporting

A failed `git` invocation reports **both** streams and keeps the **last 32KB**
of the combined output -- discard whatever comes before that. State it that way
in code and comments ("keep the last 32KB", not "truncate from the front/end",
which reads both ways). The capture points above -- the publication
`output_tail`, the commit and merge failure routes -- all assume this rule; it
is stated here once.

Two independent rules, and the first is the one that bites.

**Keep both streams.** `GitResult` captures `Stdout` and `Stderr`; a failure
path that reads only one keeps the wrong half about half the time. Tools split
arbitrarily -- `go-task` echoes its commands to stderr while
`scripts/ci-local.sh` writes its `FAIL <phase>` report to stdout -- so a
`git push` rejected by the pre-push hook surfaces task's opening chatter on
stderr and leaves the actual phase failure sitting unread in `Stdout`.

**Bound the combined output at the tail.** The reason a build failed is at the
bottom: the failing phase, the compiler line, the rejected ref.

Scoped to git subprocesses. Agent output has its own rule -- all of it logged,
never swallowed, always through a log path (CLAUDE.md, **Architecture: Logging
& Transcripts**).

**A fetch that lost the tracking ref's lock is run again.** Every worktree of a
runner's managed clone shares `refs/remotes/origin/*`, so a story fetching its
base collides with any other writer of that ref: another story's fetch (a
rebase, an AI resolve, a merge gate, a stage's preparation), or provisioning's
forward-only move of `refs/remotes/origin/<base>` to the base it settled on
(`runnerworkspace.AdvanceBaseTrackingRef`). The losing fetch fails with git's
`cannot lock ref 'refs/remotes/...': is at X but expected Y`.
`mergeflow.RunRemoteGitOn`, which every network git call goes through, runs a
fetch or pull that failed with exactly that again under `retryWithBackoff`; the
retry finds the ref where the other writer left it. A fetch is idempotent, and
the race fails a pull in its fetch, before anything is merged or rebased. A
fetch reading stdin is not retried. Provisioning's move is not retried either:
it writes only while the ref holds the value it checked, so when it loses, the
other writer's value stands and the miss is logged.

### Standing-record command lists

The runner and resolve recovery's base-red merge-gate stop is built once by
`mergeflow.MergeGateBaseRedDiagnostic` beside the shared failure-record types.
The existing baseline evaluation can identify baseline test failures while
withholding go-anyway; otherwise the judge's typed `fails_on_base` attribution
is used after any requested rerun, never inferred from its diagnosis text.
`recoverMergeGateFailure` and `routeMergeGateJudgment` return
`MergeGateVerifyFailed` with `MergeGateOutcome.Diagnostic`, through the existing
`emitMergeGateBlocked` / blocked-event standing-record path to `fsm.CurrentError`
and the family adapters in `server/internal/api/current_errors.go`. The stop
lands at `merge_test_failed` without a new clarification. It renders every
recorded `GoAnywayRefusals` entry and preserves its evidence, including a failed
fresh-worktree comparison without setup hooks or installed dependencies; it
does not re-evaluate eligibility. The CLI, TUI and Web use their shared Diagnostic
rendering. Its recorded help offers `hashd show --details`, `hashd run` after
correcting the causes, `hashd story add-commit` for repair, and `hashd close`.
Run and add-commit require no pending recovery question; help grants no action
permission. The `run_anyway` row and revision-specific acceptance rule are
unchanged, as are concrete regression repair, environment stops and evidenced
judge-requested reruns.

A surface that renders standing records offers one command list: the records' recorded `help` first, in record order, then the state-derived next steps (`hashd show` composes them in `server/internal/cli/show.go`). `hashd show` prints its records in three sections, numbered in one run across them: Errors, then Awaiting Human -- the rows the server served at the ordinary alert tier, such as a pending clarification or a review blocker -- then Notices; its record order is that order. Match on the command text alone, so a command in both keeps the record's description at the record's position. A recorded entry written `` <what it does>: `<command>` `` names its backticked command, and a matched entry prints once, at the record's position, with the record's description. Never reword an entry, reorder it within its record, or drop it for length -- the deadline raise commands, usage-limit reset guidance and agent re-authentication steps are what the operator types. Composition adds advice, never a verb; availability stays with the FSM `available_actions` guards. While the server reports work in flight on the record's entity, `hashd show`, Telegram `/show`, and the TUI and web story views do not offer its recorded help (the record still renders, names its whole-record read, and `--details` still expands it): a record is the last attempt's outcome, so its command is the operation already running. A workstream's snapshot serves the answer as `steps_withheld`. The TUI and web workstream views do not apply this to every record, and a PR-mode merge at `pr_open`/`pr_approved` is not reported as in flight -- docs/ARCHITECTURE.md states the boundary.

A compact record row says what it is not showing. A record that recorded no `help`, or whose `help` is withheld while its work is in flight, puts no command on that list (only the former says "No recorded next steps"), and a row prints the recorded reason while the record may also carry an explanation, facts, a cause and a captured output tail. In either case the row names the existing read of the record whole -- `hashd show` with `--details`, against the record's own entity -- never invented recovery advice and never a path on the server's filesystem a remote operator cannot open. Every surface qualifies it by the project -- `hashd show <id> --project <name> --details` -- because the operator running it may not be in a shell that resolves the same project. `hashd show` numbers its own rows, so its footer names `--details=N` at the record's own number; every other surface selects and withholds rows of its own, cannot compute that N, and emits bare `--details` (which expands every record). One statement, identical under Errors, Awaiting Human and Notices: it introduces no size or count cap, and it does not move a notice into the error count.

Each `hashd show` record row says when the record was made: relative while it is under a day old (`11 minutes ago`), then its date, with the year only when it is not the current year. `hashd show --details` prints the record's exact time, and `--json` carries it as `created_at`.

### Action refusals

An action refusal renders the full Diagnostic on every surface: title, body and every help line, in server order. On the web, `writeActionError` answers an htmx request with the `formRefusal` fragment (`component_form_result.templ`) under the server's own status, and `static/form.js` swaps it into the scope's `formResult` region; any other client gets the same Diagnostic's title and explanation as one text line. Panel re-renders carry the whole `*view.Diagnostic` from `formFailure`. In the TUI, action toasts and editor status lines go through `notify_error_message`.

A failure body is the server's words only when it decodes as the Hashd envelope: a Diagnostic, or the huma envelope's detail line (`hclient.decodeError`), and in the browser the `data-action-refusal` fragment. Anything else -- a proxy's text, its HTML page or its own JSON -- reads as an unreadable response naming its HTTP status and is never echoed. A request that got no response (status 0) keeps the caller's own wording, because its outcome is unknown.

## Reviews And Concerns

Per-commit reviews are cumulative across runs. Final review lookups pull the
latest record.

Per-commit reviewer concerns form a single-shot workstream-level pool for the
first final review. Once consumed, the pool stays consumed for the workstream
lifetime.

A final-review concerns verdict at `ready_to_merge` parks at
`final_review_with_concerns` for the operator's `merge` or `reject` in
gatekeeper and supervised modes. In autonomous mode the concerns step
(`runflow.HandleFinalReviewConcerns`, the run workflow's concerns activity)
first takes an automatic FIX round when a finding is minor or major, fewer than
`workflow.max_final_review_selfheal` rounds are recorded for the workstream, and
the verdict is not the same minor-or-worse set the immediately preceding round
folded. The round appends through `runflow.WriteFix`, the post-completion
reject's own append with its default findings selection, so the two cannot
drift, and writes its `final_review_selfheal` timeline row and `loop_triggered`
row in the FIX's transaction; those rows are the count. Otherwise it parks and
records a `final_review_selfheal_parked` timeline row with the complete reason
(disabled, no findings, cap reached, no progress, or unrecognized severities,
with every finding it names); the durable `state_changed` row records only the
transition, and its frame carries a short reason within the bus `ShortStr`. Operator rejects neither count nor reset
the rounds. When every finding is a nit or suggestion, the cap is neither 0 nor
reached, and the latest review row is the one the handled attempt persisted (its
id rides from the final-review activity into the concerns activity), it neither
appends nor parks: it records one `auto_dismiss` ruling per finding, authored by
`hashd` with no user id, through `runflow.AppendRulings`, each new one with its
`ruling_recorded` row (actor `system`), and one `final_review_nits_dismissed` row
for the review, all in one transaction that first rechecks the stage, plan and
latest review; and the run proceeds as an approve. The review row is unchanged
and no round is counted. WF.md, **Phase 3: Final Branch Review**, has the full order.

### Stored transcript viewers

The story page's web Transcript tab and the TUI transcript panel are two views
of the same recorded history. Evolve them together: chronological entries,
phase and prompt/response context, available outcome/token metadata, opening at
the latest entry, preserving the reader's position on refresh, and access to
complete entry content. Surface read failures separately from an empty history;
retain already displayed entries with a stale notice during failed refreshes.

Both use the server's story transcript and single-entry endpoints. On
`GET /stories/{id}/transcripts`, any `limit`, `direction` or `cursor` parameter
selects a page object; omitting all three retains the whole-history array.
The initial page contains the newest matching rows in stored chronological
order. Both viewers keep at most 200 rows, fetch older/newer pages at the edges,
and poll the updates cursor for new entries rather than polling the count.
The window bounds rendering, not history retention; evicted rows remain
available through their page cursors.
`GET /transcripts/{id}` resolves `blob_path` on the server, including paths into
run directories, and returns complete content with the original metadata. A
missing/unreadable blob is an explicit error, never a successful preview posing
as complete content. Inline-only records retain their recorded content; this
read cannot reconstruct evidence that was never captured.

These viewers show persisted entries, not a new live provider-stream protocol.
They do not change capture, retention, workstream deletion, or agent prompts.

### Chat context and evidence

`api/chat.go` assembles current story/AC/workstream orientation using the existing
runtime-status inputs, FSM derivation and plan projection. It does not eagerly
load the execution timeline. `cli/chat_read_mcp.go` owns the fixed read-tool map,
metadata indexes and complete selected evidence responses, using the standard
pin-aware CLI transport. Existing REST record readers retain project checks and
blob-path validation. `api/internal_principal.go` admits only positive numeric
GET event/transcript record paths in addition to its existing read scope; a
chat run's own token (`api/run_principal.go`) takes that scope bound to the
run's project, and reads its own conversation's messages route
(`GET /chat/sessions/{id}/messages`) and recorded files route
(`GET /chat/sessions/{id}/files/{hash}/{name}`) as the sender:
`read_conversation` is bound to the turn's conversation at launch
(`--session`), never by the agent, and `get_conversation_file` to that
conversation and its delivery directory on the runner (`--files`). Given a
file's name and copy hash, `get_conversation_file` answers the runner's copy
when it holds one that opens for reading; otherwise it fetches the
conversation's recorded copy, refuses bytes that do not match the hash, and
keeps it read-only in the launch's fetch directory (`--fetched`). The chat
launch makes that directory, fenced or not, opens it to the stage writable,
gives it to the harness to read with the other delivered directories, and
removes it when the launch ends however the tool server exits, so a fetched
copy lasts for the turn (the fence opens the delivery directory for reading
only) and a later turn that needs it asks again.
`prompts/chat_instructions.md` reaches fresh general/assist and resumed turns;
its no-subagent rule applies to Hashd chat prompts only. It lists the
project's repositories with name, kind and description (`renderChatInstructions`),
ignored ones included but not given. Session persistence,
explicit references and operator-confirmed actions keep their existing paths.
Connector reads are kept as conversation files (`chatKeepFile`), recorded with
the message (`chat_messages.connector_reads`) and named on rebuild (`chatKeptReads`).

The server launches no chat agent. Each turn's attempt is a story-less agent
stage call (`runAgentStageOnRunner`, `ForwardAgentStage`) whose `chat` body
(`runnerconnect/agent_stage_chat.go`) launches `chat`, or `chat_resume` for a
resumed session, with the launch the server resolved
(`api/chat_runner.go`). The server chooses the runner when the message is
sent, before it is written (`placeChatTurn`): a conversation whose context
story is placed runs on the story's runner, refused there as planning is
(`planningPlacement`: a fenced placement, or `runner.offline` with the move
step), and holds only while the story stays there (`storyPlacementHeld`,
checked when the call starts and when its answer is in); a chat never places
a story. Any other turn goes back to the runner its conversation's agent
session was saved on (`chat_sessions.agent_session_runner_id`) while that
runner is connected and admits the sender (`admitPlacementDestination`). A
first turn, or one whose recorded runner cannot be used, runs on the server's
runner `local` when it is connected, admits the sender and the credential
service's `CheckRun` passes for the chat agent, else on a runner
`chooseStoryRunner` picks, else is refused with its
`placement.no_eligible_runner`. The session is saved with the runner and the
working directory the runner's answer names (`chat.RunnerAnswer`), in the
guarded session update (`persistChatTurn`); a turn resumes it only on that
runner, sending the saved directory with the launch, and the runner launches
nothing when it would read another directory (`chat.ErrSessionElsewhere`), so
the turn falls back to its fresh prompt as from a session not found. A fresh
prompt carries the last question and its reply whole, whatever their size,
and within `stages.chat.restart_history_chars` (default 16000 code points, counted
over each earlier message as the prompt renders it) the first message if it
fits, then the messages before the last exchange, newest first, up to the
first that does not fit, each whole and in order (`selectChatHistory`). Where
it leaves messages out it says how many and which positions
(`chat_history_omitted`), and the agent reads them with `read_conversation`.
Nothing fits the prompt to a limit: a launch over the delivery limit is
refused whole, and one over the agent's prompt limit fails its launch. The call carries the prompt,
the session to resume and the turn's own files whole: the stored sources it
references and the images attached to it that the prompt names
(`chatTurnFiles`, `chatDeliveries`). An earlier message's images the prompt
names -- a fresh prompt's carried history, a resumed prompt's stopped
question -- travel by reference only (`chat.RunnerLaunch.Kept`): the path the
prompt names and the copy its turn delivered (`agents.ReadFileCopy`),
computed from the bytes the prompt's rendering already read and verified
(`chatAttachmentPrompt`); a resumed launch reads an earlier message's
attachments only to render its interrupted question's images, and resends
none of them. The runner
names each reference's copy under the conversation's delivery directory in
the prompt and writes nothing for it (`deliverChatFiles`); when it does not
hold the copy, as after the conversation moves to another runner, the agent
fetches it with `get_conversation_file`, for the turn. The turn's own files
are recorded under the server's delivery root, by name and copy hash
(`keepChatDeliveries`), before the call is forwarded, and an attempt whose
files cannot be recorded is refused (`chat.delivery_record`); an input whose
own message and files exceed the forwarding delivery limit refuses the send
before anything is written (`chat.delivery_limit`), and no earlier file
counts toward it.
When the context story's workstream is placed on that runner and past
provisioning, the call carries its checkout binding (`chatStoryCheckout`:
workstream, work owner, branch and the placement epoch `storyPlacementHeld`
compares), and the runner locates it as a story file read does
(`runnerworkspace.Host.Locate`); while that checkout is there the agent reads
it, uncommitted files included, taking neither the checkout's lock nor the
clone's hold. Otherwise the agent reads its sender's chat view on that runner
(`runnerworkspace.AdvanceChatView`): one detached checkout per person, project
and repository (the context story's target repository, else the project's
repository, the primary one in a project with several), brought to the
default branch's current commit under the clone's hold at the start of each
turn, read without the hold, left in place between
turns, and removed with its clone (`dropManagedClone`). The chat launch shape
writes nothing and the fence's read-only containment applies. Each stdout line
reaches the server as one progress entry, where `chat.ParseStreamLine` and the
action filter run as before; the answer carries the launch's facts, its final
text, session id and read refusal among them. Each launch of a turn keeps one
record under the conversation's delivery root, named by turn and stage
(`chatLaunchRecord`): the prompt sent, each stdout line as it arrived, and the
answer's stderr and ending, or the error the call ended with; the runner's
transcripts are not also kept. The calls its answer carries,
priced, are recorded against the context story and the credential the launch
ran on (`recordChatCalls`), whatever the turn's outcome. On the runner, the
conversation's copies live in one directory in its records, kept between
turns; a copy is written once and no turn removes or replaces one, so turns
of one conversation running at once never move each other's files. Each turn
notes the directory with its project and conversation, and a deleted
conversation's copies on every runner that holds them go through the
ownership exchange (`types.RunnerHolds.Conversations`); the server removes its
own delivery root when the conversation is deleted. The read-only hashd tools' token is the call's
run token, scoped to the context story when there is one, else the project.
A lost runner or a moved story fails the turn naming the runner; an operator
stop withdraws the call and keeps the streamed text. A chat turn takes no
runner slot, no workstream execution claim and no code map.

TUI `ChatContext` carries the actual entry/panel/record and captures Help Draft
in `detail_modals.py`; existing `session_list.py` selection and `chat.py` send
paths retain session identity. Web `static/chat.js` labels the current page and
panel; the shared `clarChatButton` captures the question and live draft into the
existing message endpoint's explicit `literal_context` field; task/draft stays
in `message`. `OpenClarificationChat` finds/creates the existing
per-question session and uses `SendChatMessage` for explicit drafting. These
paths preserve ordinary server access/dispatch guards and confirmation.

`api/chat.go` computes `literal_prefix_bytes` while inserting a user turn,
storing its readable prefix and authored text once in `content`.
`resolveChatContent` preserves the prefix on send. Cold replay and the historical
question quoted beside a stopped reply keep the complete authored text;
`replayChatContent` checks only the suffix for unavailable references and adds
the source Diagnostic as a notice in that turn, never a rebuild refusal. New
messages still refuse unresolved references. Legacy rows default to zero.
The other production content writer is the assistant-result insert and leaves
zero. There are no production content-update paths; a future rewrite must
preserve or recompute the boundary, never leave it pointing into changed text.
Display reads -- a person's `GET /chat/sessions/{id}/messages` content and an
untitled session's list preview -- serve only the text after
`literal_prefix_bytes`; the prompt, cold history rebuild, stopped-question
replay, search and the agent's `read_conversation` (the same GET under a run
token) keep using the complete stored content.

Help Draft's reopen checks are client safeguards, not per-session server turn
exclusion. Web cannot confirm completion from unreadable history or a trailing
user message, so automatic drafting is withheld; its existing manual composer
remains available. Simultaneous client sends are not serialized by this change.

### Web planning projection

The Plan page reads `GET /api/v1/projects/{project}/tech-tree` through the authenticated Web hclient and generated contract. The service preserves authored content and raw references; it does not resolve dependencies. The existing Suggestions fragment appends the `plan-tech-tree` OOB surface on discovery events and reconnect, using the same renderer as the initial page. Empty cache and read failure are distinct; an empty cache does not establish whether projection ran successfully. Storage and lifecycle remain owned by the server tech-tree/discovery machinery.

### Review feedback classification (current implementation design)

This assigned work is unshipped and held for the decisions listed in the adapter
contract above. Its low-touch finding-disposition contract lives in
[WF.md](../WF.md#low-touch-finding-disposition-fix-completion-is-authoritative).
Classification is a registered, configurable model invocation through the existing
agent execution machinery, with a shipped Markdown prompt and normal prompt
overrides, validated structured output, existing credentials, diagnostics,
cancellation, saved prompt/output and usage accounting. It organizes supplied
feedback without repository tools or a second code review. It does not introduce
a workstream FSM transition merely to populate a selection form.

**Latency goal: the classification model call should complete in under 10 seconds.**
This is a performance target to measure, not an execution deadline. Do not add a
hard timeout, kill, cancellation, automatic retry or model fallback to enforce it.
Exceeding 10 seconds is not a classification failure; continue showing progress.
This design adds no hard timeout of any duration. Existing execution-policy
integration must be explicit, not a hidden deadline derived from this goal.

Default candidate: Anthropic Haiku 4.5; Sonnet is configurable through the same
stage model/agent settings, not a separate provider client. Choose the shipping
default using latency and extraction quality on actual feedback, not price or
model naming. Register the invocation, settings and generated defaults together;
no hard-coded model in a form handler. The comparative experiment is separate
from product implementation and does not change live settings or findings.

## Runtime topology and repository ownership

Hashd uses **Temporal** for workflow orchestration with these components:

| Component | Purpose |
|-----------|---------|
| **temporald sidecar** | Runs the pinned temporal-server that coordinates workflows and persists their state |
| **In-server worker** | hashd-server hosts the Temporal SDK worker that executes workflows and activities |
| **Workflow-ID singletons** | One workflow per unit of work (`run:{project}:{ws}`, `plan:{project}:{number}` -- the legacy `plan:{project}:{story}` for a run started before the move to the number -- `merge:{project}:{ws}`, ...); a duplicate dispatch fails instead of double-running |
| **Human-gate signal** | Parks the run workflow for human input; `hashd approve` / `hashd reject` resume it |

Workflows run asynchronously. `hashd run` dispatches the run workflow and returns immediately.
Monitor via `hashd watch` (TUI) or `hashd show`.

For the canonical model of how a workstream's runtime position is described — stage, status, substage, operator commands, and recovery from crashes — see [Workstream State Model](../WF.md#workstream-state-model).

### Workstream target branch

Every step that acts on a workstream's base reads one resolved target,
`reqs.ResolveWorkstreamTarget` (`server/internal/reqs/repo_resolve.go`); the
semantics, validation and failure on a missing branch are in
WF.md, **The workstream's target branch**. `target_branch_guard_test.go`
holds the sites that read a repo default or a recorded `base_branch` on
purpose, each with its reason.

| Action | Surface | Endpoint | Availability |
|---|---|---|---|
| choose a base for a new workstream | `hashd run STORY --base BRANCH` | `POST /stories/{id}/run` (`base_branch`) | `start_impl`; approved stories only |

Workstream and snapshot reads carry the fixed `base_branch`. Provisioning owns Git
validation and remote existence checks; the synchronous run endpoint does
not launch Git. Story records have no base pin or branch policy.

### Repo Ownership

The server owns each project's repository at a canonical in-tree path
(`<ops>/repos/<name>`): `hashd project add` on a local path creates a **symlink**
to the operator's repo, while a remote add (`--clone`/`--bundle`/`--create`)
produces a server-side **clone**. Every agent run and git operation resolves
through this canonical path, so the CLI never needs to know a repo's real
location — the same reason repo-scoped agent flows (`repo edit --suggest`) pass a
repo **name**, not a client-computed path, and work identically in local and
team mode. When an ingested project is registered, the server writes the
request's git identity as the repo-local `user.name` / `user.email` wherever
they are missing, through the doctor's identity writer
(`DoctorRepairSubRepoIdentities`) — the client cannot, because the ingested
checkout lives on the server. The server also creates an empty "Initial
commit" under that identity when the ingested repository has no commits, and
refuses registration when it has no commits and no identity was supplied.

Once a remote add (`--clone`/`--bundle`/`--create`) has ingested the repository, the client never touches it: `hashd project add` runs no git or shell command against the server-returned path and reads no file there. It resolves git identity from client-side sources and the server's detection, and sends it as `git_name` / `git_email` in `POST /projects`. It refuses a multi-repo container topology, which only a local add can bootstrap. A `--bundle` ingest leaves the server repository with no remote; it has none until `hashd project set-remote`.

`hashd project remove` unlinks a `linked` repo's symlink (never its target),
deletes an `ingested` repo the server created, and **preserves** an `adopted`
or pre-provenance directory, since it never deletes content hashd did not
create. (`repo_origin` on the project config records `linked` / `ingested` /
`adopted` so remove knows what it may and may not delete.) For a name with no
registered project, `hashd project remove <name> --yes` falls back to
`DELETE /ingress/{name}`, and without `--yes` it only says so.
Removal still asks each story's runner to remove that story's checkout. Once
the project's database is gone, every connected runner is told what it owns
may have changed (`announceOwnershipChangedToRunners`) and its ownership
exchange removes the project's clones and code maps; a runner away at the time
does it when it connects. The server keeps no record of removed projects.

Each successful ingest (create, clone or bundle) writes an **ingest marker**,
`hashd-ingested`, inside the new repository's git directory
(`<ops>/repos/<name>/.git/`), so it is never in the working tree and never
committed. It is written only after the git step succeeds, so an ingest still
in progress is unmarked; if the write fails, the ingest removes its directory
as a git failure does. Directories that predate the marker are not marked.
`reqs.HasIngestMarker` is its one reader.

An ingest whose project is never registered (registration failed, or the add
was interrupted) leaves `<ops>/repos/<name>` behind. Such a directory is a **clearable
leftover** when no project `<name>` is registered (no
`<ops>/projects/<name>/config.yaml`), no registered project of any name keeps
its repository in it (`POST /projects` stores an in-tree `repo_path` such as
`<ops>/repos/<name>` as given, whatever the project is called), the entry is a
real directory and not a symlink, and it carries the ingest marker. The
synchronous `DELETE /ingress/{name}` removes a clearable leftover through the
same legacy-path checks `project remove` applies to an ingested repo, and
refuses anything else, leaving it untouched:
`project.ingest.not_found` (404) for a missing directory,
`project.ingest.registered` (409, use `hashd project remove <project>` for the
project that holds it, named only when the caller can see that project),
`project.ingest.not_directory` (409) for a symlink or non-directory, and
`project.ingest.unmarked` (409); hashd did not create the last two and will
not delete them. In team mode the route takes `{name}` through the same
project visibility check as the other ingress routes.

After a remote ingest whose registration fails or is aborted, a caught
interrupt included, `hashd project add` calls `DELETE /ingress/{name}` itself,
detached from the signal that ended it, and returns the original failure
either way. A successful cleanup drops only that failure's advice naming the
removed server path, so nothing offers to register it. If the cleanup fails,
the failure keeps all of its advice and gains a related failure that names the
server path that remains, carries the cleanup's own Diagnostic and points at
`hashd project remove <name> --yes`. A remote `--suggest --no-interview` exit
registers nothing and leaves its copy for a retried ingest to replace, and so
does a killed process. The Web's create flow does the same after a clone or a
new repository whose `POST /projects` fails: it calls `DELETE /ingress/{name}`
detached from the browser request and renders the registration refusal as the
server wrote it, adding that the name can be used again, or, when the cleanup
fails, the same related failure naming the remaining server path, the
cleanup's reason and `hashd project remove <name> --yes`. A create from a path
the server can already see placed nothing and clears nothing.

A retried remote ingest (`/ingress/create`, `/ingress/clone` or
`/ingress/bundle`, the bundle before its upload streams) applies the same rule
to `<ops>/repos/<name>` first: it removes a clearable leftover and continues as
a fresh ingest, claiming the directory again through `prepareServerRepoDest`'s
atomic `os.Mkdir`, the one place a fresh server repo directory is claimed. It
refuses a registered project's directory with `project.ingest.exists` (409,
next steps: `hashd project remove <project>` or `hashd project download
<project>` for the project that holds it) and an unmarked directory or a symlink with
`project.ingest.exists` (409, help: hashd did not create it and will not
delete it, so choose another name or remove the directory from the server
host), leaving either untouched. `reqs.IngestExistsError` builds that
Diagnostic for the handlers and for `prepareServerRepoDest`, which reaches its
own exists branch only when another add claimed the directory in between and
gives both help lines. Concurrent adds of one name are not otherwise
serialized.

The check and the removal hold the project lifecycle lock for `<name>`.
`POST /projects`, and `PUT /projects/{name}/config` setting `repo_path`, hold
the same lock from before they validate the repository path until `config.yaml`
is written, keyed by the project name and by each `<ops>/repos` entry the
repository lies in, taking them in sorted order. An entry is found both
lexically and through symlinks, so a repository linked in under another name
(as `CanonicalizeRepoPath` links one given through an alias of the ops dir)
counts as kept in the entry it resolves into. A
registration of the directory therefore either completes first and the delete
is refused as registered, or starts after the removal and finds no repository:
a `POST /projects` that reports success always still has its repository.

`GET /projects/{name}/repos` and `GET /projects/{name}/repos/{repoName}`
advertise repository management actions through `fsm.ActionAvailability`,
computed from `server/internal/fsm/repo_fsm.json` and the soft-delete
active-workstream check by `fsm.RepoAvailableActions`
(`server/internal/fsm/available.go`):

| Action | Availability row (`GET /projects/{name}/repos` / `GET /projects/{name}/repos/{repoName}`) | Endpoint | Offered when |
|---|---|---|---|
| Add a repository | `add_repo` ("Add repository") on `available_actions` | `POST /projects/{name}/repos` | The project has at least one `project_repos` row (omitted for single-repository projects) |
| Make primary | `promote_to_primary` ("Make primary", destination `primary`) on `repos[].available_actions` / `available_actions` | `PUT /projects/{name}/repos/{repoName}/status` (`{"status": destination}`) | Repository status is `active`, `reference`, or `ignore`; listed with `available: false` and the promotion-fields guard message in `note` when raising tier with empty description or non-skipped test/build command |
| Make active | `set_active` ("Make active", destination `active`) on `repos[].available_actions` / `available_actions` | `PUT /projects/{name}/repos/{repoName}/status` (`{"status": destination}`) | Repository status is `reference` or `ignore`; listed with `available: false` and the promotion-fields guard message in `note` when raising tier with empty description or non-skipped test/build command |
| Make reference | `set_reference` ("Make reference", destination `reference`) on `repos[].available_actions` / `available_actions` | `PUT /projects/{name}/repos/{repoName}/status` (`{"status": destination}`) | Repository status is `active` or `ignore` |
| Stop using | `soft_delete` ("Stop using", destination `ignore`) on `repos[].available_actions` / `available_actions` | `PUT /projects/{name}/repos/{repoName}/status` (`{"status": destination}`) | Repository status is `active` or `reference`; listed with `available: false` and the blocker message in `note` while a non-terminal workstream targets the repository |
| Edit repository | `edit` ("Edit") on `repos[].available_actions` / `available_actions` | `PATCH /projects/{name}/repos/{repoName}` | Every repository (the only action on the `primary` repository) |

The Web Repositories section takes its controls from those rows (including list-level `add_repo`) and sends each status change using the row's served `destination`. The TUI Repositories screen takes its controls from the same `available_actions` rows (including list-level `add_repo`) and sends each status change using the row's served `destination`.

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

`stories.started_at_ns` is the first planning-slot acquisition. Its nullable
`ended_at_ns` records the current terminal disposition; reopening clears the
end and retains the first start. The acquisition/status CAS owns these writes.
Story detail and list responses expose these columns as nullable `started_at`
and `ended_at`, as do the full story records in dump and lineage reads. They
use the existing UTC story timestamp format; missing clocks stay null without
falling back to record creation or JSON. A null end does not establish liveness.
Story detail and list reads also expose `terminal` from `fsm.IsTerminalStoryStatus`,
so clients distinguish unfinished stories from terminal stories with unrecorded ends
without maintaining their own state set.

`microcommits` records each planned or FIX item as a relational identity: the
workstream, authored label and revision. The plan writer synchronizes membership
and completion in its existing transaction. Ordinary edits retain identity;
explicit replan replacement retires the discarded tail and gives reused labels
new revisions. Accepted selection records first start, and completion/skip
records end. A selection removed or completed before consumption is retained
as evidence-only; it starts no microcommit. Retired records survive workstream cleanup.

`stage_executions` records occupancy at existing owned boundaries. Story stages
use their content owner; local runner stamps use their claim; assigned whole
stages use their unique command cursor. Reservation starts whole-stage occupancy,
consumption or final cursor closure ends it, and accepted inner substage writes
carry that whole stage's row as `parent_id`. Local workflow occupancy and an
assigned stage can overlap, as can a parent and child: never sum overlapping
spans. Repeated delivery keeps the original occurrence. Stamps and their records
commit together; keyed runner-stamp database faults reach the existing stage
failure reporting instead of silently losing the record or starting unrecorded
work. The `runner-substage-write-failure` workflow version preserves recorded
histories' ignored-error continuation. Activity retry policies are unchanged.

Actual runner execution uses separate `process_started_at_ns` and
`process_ended_at_ns` columns, from the accepted result. A joined late result
may supply process evidence after occupancy closed; it cannot reopen occupancy.
`agent_calls.stage_execution_id` links calls to the exact server-bound assigned
stage or story content owner. Inner-agent attribution does not guess a substage
by name or time, and agent totals are not duplicated on stage rows.

All new timestamps are nullable INTEGER epoch nanoseconds. NULL means unknown,
not zero or upgrade time; outcome distinguishes ended work with an unknown time
from an unfinished record. The forward migration fills current plan membership
with unknown times, current story ends from directly recorded facts, and whole
stage boundaries from exact cursor-linked reservation/consumption evidence. It
does not attach old labels to current plan revisions or infer process times from
occupancy. Migration 225 materializes supported historical substage intervals
once, with source event IDs, only for workstreams without native substage rows.
Native rows take precedence for the entire workstream: old event/native clocks
were captured separately and cannot prove a safe cutover. Historical coverage
is best effort; a native-era story's chart may begin after the story itself.
Unclosed historical spans are not backfilled into the live open-stage slot.
Original events remain intact. Missing story attribution or endpoints remain NULL. `ended_by_ns`
is a recorded upper bound for an unknown end, never an exact ending timestamp;
`ended_by_event_id` identifies the event proving that bound. Whole-stage bounds
attach only to the exact cursor-backed reservation, without replacing known ends.

`GET /reports/story-stages?project=...&story=...` resolves the story reference
once and reads narrow `stage_executions` columns by `(project, story_number)`.
Its response names the canonical story in `story`. It replaces the workstream
stages route in lockstep with clients. `GET /reports/active-stories` reads the same
occupancy kinds with indexed window-overlap queries, groups by recorded story
number, and unions overlapping spans per story before counting activity. Neither
read pairs events or maps historical records through current workstreams.
Planning/editing occurrences are not added to the existing execution chart.
The runtime count remains authoritative for `now`; an unknown end is not proof
of a running story. A stopped span with `over_by: null` retains its start but no
invented duration. Unknown starts contribute coverage without a positioned bar.
The mixed-cycle `runs` record remains a separate follow-up.

---

### Project-describe map-reduce (project add)

`hashd project add --suggest` describes a whole project -- for a multi-repo
project, every repo -- as one server-orchestrated map-reduce, so the CLI stays a
thin dispatch+await client instead of running N describe agents itself. The CLI
POSTs `/projects/describe` (config-load-free, because the project does not exist
yet; every sub-repo path must resolve under `root_path`) and awaits a single
aggregate `pm_describe_project_completed` event under
`pmdescribeproject:{project}`. The workflow runs `RunProjectDescribe`, which
describes the primary repo first (its summary frames the others), fans the rest
out in parallel, reduces them into the project description via a synthesis pass,
then analyzes tech. Per-step failures become warnings and never abort the run.

Each step reports its own progress as it runs, on the server or on a runner,
under its own describe ID with `parent_describe_id` set to the run's, so a
reader correlates them without parsing step IDs: `pm_describe_started` (target,
repository for a per-repo step, the agent the stage launches and its effective
`stages.pm_describe.timeout`) as each attempt's agent starts, when that timeout
starts counting (`agents.RunStageOptions.OnAttemptStart`; a retried attempt
reports another, and a runner forwards it as a progress entry), a
`pm_describe_file_read` for each file its agent
reads, as its harness's adapter reports them from its stdout
(`agents.RunStageOptions.OnFileRead`, `harness.FileReadWatcher`; a harness
with no such reader reports none, and a runner forwards each as a progress
entry of its agent stage call), and
`pm_describe_completed` on every exit, ok or carrying the same error text the
step's aggregate warning records. A single-target describe emits the same
`pm_describe_file_read` under its own describe ID. They are published on the bus
and recorded once the project DB exists; at add time they are publish-only.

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

Single-repo projects skip the map-reduce: one `description` pass plus tech. The
per-repo describe/synthesis prompts and the `describe_repo`/`synthesis` stage
targets are the same `pm_describe` stage parameterized -- see the [Agent Contract](AGENT_MANAGEMENT.md#agent-contract)
retry table for its crash-safety tier.

`hashd project repo edit <name> --suggest` (an existing project) rides the same
agent surfaces, but the CLI sends the repo **name** rather than a path: both
`POST /projects/detect` and `POST /projects/describe` accept an optional
`repo_name` that makes the server resolve the repo's working path from the repo
it owns (`reqs.ResolveTargetRepoPath`). So the suggest flow needs no
client-computed path and works unchanged in remote mode. `POST /projects/detect`
also accepts a `launch_failure` text, only with `suggest`, which narrows the
dispatch to the requested repository and reaches that repository's detect
prompt unchanged.

Where the agents launch: a registered project's suggestions run on one runner
chosen for the requester before dispatch (`chooseStoryRunner`), as story-less agent stage calls
(`ForwardAgentStage`) on the requester's clones at each repository's default
branch. Such a call's stage input never rides its request frame: the runner
fetches it once, whole, under the forwarded request
(`POST /runner/requests/{id}/input`), and a second fetch is refused. A registered project's `project describe --suggest` and `project tech
--suggest` (`POST /projects/{name}/describe`, `POST /projects/{name}/tech`,
`PMDescribeWorkflow`) run one `pm_describe` launch there; for a
multi-repository project that launch reads a view of every registered
repository whose status is not `ignore`, each under its name in one directory,
since a runner keeps no root clone. `repo edit --suggest` (`POST
/projects/describe` with `repo_name`, `PMDescribeProjectWorkflow`) describes
that single repository there. The primary-first, parallel-repositories and
synthesis map-reduce above applies only to the add-project wizard
(`root_path`), which launches its steps on the server unless it names a
`runner`. Then `root_path` and every `repos[].path` are absolute paths on that
runner: the runner checks them (each exists, symlinks resolved, each repository
under the root), and the steps launch there as `Path` calls that read them in
place, with no clone, view, project database or project config, so the server
reads nothing at them and the launch resolves from the system layers. The
wizard's `POST /projects/detect` takes the same `runner`, refused with
`repo_name`: `repo_path` is then an absolute path on that runner, which runs
the repository scan (`config.DetectProject`, giving the detection, its
adapters and warnings, and the root and sub-repositories that become detect
jobs) and reads each job's detect prompt seed there. The server checks that
answer (an absolute root, each sub-repository under it, a seed for each),
renders each prompt from its seed with its own templates and overrides, and
launches each detect agent on the runner as a `Path` call at that
repository's path; detect and `pm_describe` sign-ins are both checked against
that runner's stored login record. Naming a
path on a runner before its project is registered (`admitAddTimeRunner`) takes
its owner for a Private runner, anybody for an Anyone runner, and a server
administrator for a These projects runner, beside the runner checks every
admission makes; a refusal is the 403 `RunnerScopeRefused` and reads nothing.
`hashd project add <path> --runner <runner>` (`POST /runners/{id}/project-add`,
`ForwardProjectAdd`) runs the whole add on that runner under the same
admission: the runner starts its own `hashd project add` as the person, with a
run token of subject kind `project_add` that lives only while the relayed
request is pending, so the wizard's detect and describe agents launch there on
that path and its output and typing are relayed over the request's
server-sent events and `POST /runners/{id}/project-add/{add_id}/input`.
The add keeps the runner's isolation context, so its command trials start
inside the same ops-dir fence as the runner's stages. On a These projects
runner its `PATCH /runners/{id}/access` names only the new project, which the
server adds to the list as it stands under its runner-access lock
(`AccessChangeSelection`).

Workflows execute asynchronously on the in-server Temporal worker.
Human gates park the run workflow on the `human-gate` signal channel until the operator's decision arrives via API.

## Sync endpoint safety and cross-host serialization

### Why a sync endpoint orders side effect before CAS

FSM safety for synchronous endpoints: external side effects first, then the
atomic CAS database write. That ordering is safe **only** when the side effect
is idempotent, and the requirement is load-bearing rather than stylistic.

A crash between the side effect and the CAS leaves the database unchanged, so
the retry passes the same check at the top and performs the side effect again.
Two concurrent requests behave the same way: both pass the check, both act, one
CAS wins. Idempotent checks at the top are what make crash-retry survivable on
that basis.

An operation whose side effect cannot be made idempotent does not belong on a
sync endpoint. It belongs in a workflow, where the retry is Temporal's to reason
about rather than the caller's. The rule for choosing between them is in
CLAUDE.md, **Workflow vs Synchronous**.

`POST /ingress/clone` clones inside its request, bounded only by
`timeouts.reqs.ingest_clone_timeout`. Asked with `Accept: text/event-stream`
(as `hashd project add --clone` asks), it answers as an SSE stream: a
`progress` frame for git's `--progress` output as git writes it --
`{"line": ...}` for a line git finished, `{"line": ..., "in_place": true}`
for an update git rewrites in place on one line (CR) -- then one final frame, `result` (the JSON answer's body) or
`error` (the same huma error body, its `status` included). Without that header
it answers once, as the Web uses it. Either way the clone is bound to the
request: a client that disconnects ends git, and the failed clone's directory
is removed.

### Lock topology

Cross-host workflow serialization uses Temporal workflow-ID singletons; a local
file lock does not provide it. Planning and edit sections acquire `pm:{project}`
and then `reqs-lock:{project}`; document editors acquire the artifact singleton.
See WF for the singleton families and what each section holds.

Housekeeping is the exception worth knowing: it acquires only `pm:{project}`,
and its REQS cleanup uses the local `reqslock` flock rather than
`reqs-lock:{project}` -- so it gains no cross-host exclusion against
artifact-lock holders. That flock separately fences physical REQS/Git writes,
including surviving Git children through an inherited descriptor; preserve that
fence.

New-rule `local` and `pr_approved` merge attempts enqueue once per admission in
`mergequeue:{project}`, deduplicated by workflow ID, run ID and admission number
(`MergeChuteRequest.Admission`), in the order that workflow accepts their enqueue
signals, per project; an execution re-admitted after a hold enqueues again under
its next admission, which is not a duplicate. Their event-driven
entry wait has no elapsed limit and retains the `acquire_lock` stamp. Runner
admission is awaited at the grant. A busy singleton start reports the occupant
and keeps its queue position until re-granted, without a stop or redispatch.
The `merge-chute-fifo` version marker is selected at attempt entry, before
activities, and carried through continuations. It retains the bounded
`merge_lock_wait` race and `merge_busy` handling for attempts started before the
upgrade. A new-rule `MergeWorkflow` archive (`runMergeArchiveLocked`, from the
already-merged and resumed recoveries, `runExternalPRMerge`, `runPRApproved`
and `runArchive`) enters the same queue under the execution's next admission
(`withMergeChuteAdmissions`): `AcquireMergeLock` routes the `archive` kind to
`acquireMergeChute` when `MergeInput.ArchiveChuteFIFO` is set, first giving
the runner slot back (`releaseRunnerSlotBeforeRequeue`) and asking for it at
the grant (`askSlotAtNextGrant`), since work waiting in line for the lock must
leave its runner's capacity to other work. The `merge-archive-chute-fifo` marker, asked at attempt entry only when FIFO is
chosen and carried through continuations as `ArchiveChuteFIFO`, keeps earlier
attempts' archives on the bounded singleton race (`acquireSingletonChild`)
with their recorded deadlines and `merge_busy` stop. Beside it, and only when
`ArchiveChuteFIFO` is chosen, `MergeWorkflow`'s first task sets
`MergeInput.ArchivePrepareFirst` from the `merge-archive-prepare-first` version
marker (carried across continuations); `WorkstreamRunWorkflow` pins
`WorkstreamRunInput.ArchivePrepareFirst` with `pinRunChange`
(`run-archive-prepare-first`) and sets it on `archiveIn` with
`ArchiveChuteFIFO` for its inline external-merge archive (`runAllCompleteLeg`,
`runner_outer.go`). Under `ArchivePrepareFirst`, a pushing direct merge settles its checkpointed
code publication (`PublishLocalMerge`) inside `merge_local` before releasing
`mergelock:{project}` (stopping immediately as an unfinished archive via
`archiveSectionError` if publication fails, without running `prepare`), so no
intervening direct merge can overtake an unpublished landing. Then
`runMergeArchiveLocked`
stamps `finalize`, writes the already-merged landed row (`recordMergeLanded`)
once before the first preparation (never inside the lock body), and runs the
`merge_archive` whole-stage activity with `Phase: ArchivePhasePrepare` outside
`mergelock:{project}` and outside the `reqs-lock:{project}` and
`spec-lock:{project}` artifact locks before enqueueing in
`mergequeue:{project}` (holding the runner slot during preparation and
returning it at enqueue as today). Inside `ArchivePhasePrepare`, if any documentation destination has not
completed M032 (checked from M032's ledger via `m032.DocumentationComplete`),
preparation skips without writing SPEC so its locked pass runs M032 and the
whole pass as on the base branch. Otherwise, after documentation worktree setup,
the runner releases the shared clone locks (`Held.ReleaseRepository`) on both
the primary repository and any acquired requirements/document-store repository
before launching `pm_docs` -- `ReleaseRepository` keeps the workspace lock
descriptors in `pm_docs`'s inherited process scope and drops only the shared
repository descriptors -- so concurrent locked merges or archives sharing either
clone never stall behind the agent. A preparation error takes the same exits as
a lock error (`archiveSectionError`, then `cancelArrivedAfterLanding` /
`cancelledAfterLanding`). Once granted admission, `MergeLockWorkflow`'s
`archive` case acquires `reqs-lock:{project}` and `spec-lock:{project}` and
runs the whole pass (`ArchivePhaseWhole`): it reuses the checkpointed SPEC
preparation when valid (or generates SPEC itself when none is prepared), burns
REQS, commits each destination, mechanically replays onto a moved destination
when it applies cleanly, and on a destination conflict discards and regenerates
inside the lock (at most once per destination, stopping deterministically with
`documentationConflictedTwice` on a second conflict), then completes locally
and delivers (recording `completed` only after delivery). A pause at
`acquireMergeChute` leaves the queue with no position, preserves the
checkpointed preparation (`SpecPrepared`), and re-enqueues at the tail once
released. Executions without `ArchivePrepareFirst` run only the whole archive
pass (`ArchivePhaseWhole`) inside the locks; both rules contend on the same
`mergelock:{project}` singleton so old and new lock holders never overlap. The run workflow's inline
external-merge archive (`runAllCompleteLeg`, `runner_outer.go`) takes the same
route without `MergeWorkflow`'s entry, so it supplies that entry's setup
itself: the run's runner admission (`withRunnerAdmission` at the run's own
boundary) for the slot handoff, its own admission count
(`withMergeChuteAdmissions`), the `MergeChuteFIFOMemo` memo, and
`ArchiveChuteFIFO` (plus `ArchivePrepareFirst` when pinned) on the archive's
input. The run pins `ArchiveChuteFIFO` at its
start (`pinRunChange`, `run-archive-chute-fifo`) and carries it through
continue-as-new as `WorkstreamRunInput.ArchiveChuteFIFO`; a run started before
it keeps the bounded race. A bounded archive's deadline is
`historicalArchiveWait.bound`: the value the execution's recorded timer
snapshot (`temporal/timers.go`) carries for its route, and for an execution
that recorded no snapshot the value it shipped with
(`retiredArchiveWaitDefaults`). The archive-only and forge-merge settings are
retired from `defaults.yaml`, so nothing current reads them. Before preparation
and before a queued archive enters the chute, `runMergeArchiveLocked` stamps
its `finalize` substage: a merged workstream with no merging stamp and no
archive failure reads `done`, so without it preparation and the wait would read
finished. The stamp makes
`fsm.ArchiveUnfinished` hold, so the owner's liveness decides the status,
until the archive's completion retires it or the owner's exit clears it
(`MergeClearSubstage`, or the run's guarded `MergeClearRunSubstage`). Exclusion with
all these callers remains solely the `mergelock:{project}` singleton ID.
Housekeeping exempts live FIFO waits, identified by the owning execution's
memo, from elapsed-age reaping; legacy waits retain their age bound. The
`acquire_lock` failsafe asks the merge workflow (`mergeFIFOWaitAlive`). A
queued archive waits on a `merged` workstream, which that failsafe does not
sweep, so the engine janitor's terminal grace is the age bound it would meet:
its OPEN pass leaves a merge or run execution of a merged workstream open
while that execution carries the memo or cannot be read, and cancels one
without it as before. The archive's section keeps its own body bound, and
`SettleUnfinishedArchive` keeps its live-owner exclusion
(`fsm.ArchiveActivity`: the merge workflow, else the run workflow). The durable
queue resumes after restart and does not independently gate shutdown; its
counted merges still have to reach their stopping points.
A plain or forced cancel through `POST /flow-runs/{id}/cancel` while queued
withdraws on a disconnected context, including when the grant races the cancel,
and starts no section. Once the child starts, its body timeout and existing
release recording and cancellation contracts apply.
A queued attempt also leaves the queue for a hold without closing
(`acquireMergeChute`). `AskWorkstreamToCheckHolds` signals the exact open
`merge:{project}:{ws}` run as it signals the run workflow. The attempt reads
that signal, and its grant, as a prompt to look. `HoldBoundaryInspect`
(`api.Server.InspectHoldBoundary`) reads `coveringHolds` without asking for a
runner slot or writing an acknowledgement. A grant whose runner admission is
pending looks through that admission's own `CheckHoldBoundary` instead,
carrying `MergeLockHolder` so runner capacity is waived and the lock holder is
admitted at once. The two routes handle a non-capacity hold at the grant
differently: a PR merge or an archive sends `Withdrawable`, so under any hold
`CheckHoldBoundary` clears the run's acknowledgement, acknowledges nothing and
answers `Withdraw`; the attempt then withdraws and leaves the chute,
acknowledging through `CheckHoldBoundary` at `MergeChuteQueuedBoundary` (which
keeps the acknowledgement). A
direct local merge, and a PR merge started before `merge-chute-hold-v1`, checks
through `awaitHoldBoundary` with `MergeLockHolder` (not `Withdrawable`): under
a hold it acknowledges at its boundary (preserving `merge_lock_holder` on the
acknowledgement) and keeps its grant, and when the hold ends it is awakened
directly and admitted at once, whatever its runner's load.
Before it acknowledges, a PR attempt returns the workstream to its admission
origin (`MergeTransition` by `MergeAbortTarget`) and clears its merging
substage (`MergeClearSubstage`); an archive does neither, whatever admission
origin it carries, and holds in its merged state. Every attempt that leaves the queue gives its
runner slot back before it acknowledges (`releaseRunnerSlotBeforeRequeue`,
retried until it lands), since a hold released before the boundary reads it
takes nothing back there; released through
`releaseWorkstreamAcks`, it re-admits it (`MergeReadmit`: `start_merge` with
merge liveness answering none, the open merge being this execution) and
enqueues at the tail (an archive skips the re-admission). The `pr_approved`
and `archive` lock kinds leave the queue; a local attempt waits for its grant. `MergeChuteRequest.Admission` counts its admissions, so a late grant to a
withdrawn one is not taken. `execution_holds` carries no merge identity. The `merge-chute-hold-v1` marker,
selected as the attempt enters the chute, keeps earlier queued attempts on the
grant-or-cancel wait.
When a preparation's rebase inside the hold drops a conflicting `merge_doc_update` tip (`PreValidateResult.droppedDocs`, unexported and off the `RunnerPostRebaseFailure` wire), once that preparation's existing verification passes the hold records `merge_gate_changes` review provenance across the dropped tip and rewrites the documentation on the rebased code through `MergeCalls.LaneDocs` (bound by `merge_approved_stage_body.go` via `port.laneDocsSource`, calling `mergeflow.WriteLaneDocs`), recording `merge_gate_changes` across the replacement commit as well, before publishing and asking the forge to merge; a nil `LaneDocs` writes nothing. The rewrite keeps the merge lock without re-entering the queue, adds no extra test or proof beyond what the hold's rebase already required, and displays only the existing `pre_merge_tests` substage and the `pm_docs` agent invocation (`AgentStageAttempts["merge_approved"]` includes `pm_docs`, `assignedFixupOperation` allows `OperationMergeDocUpdate` for `merge_approved`, and in `spec_mode repo` `merge_gate` and `pre_merge_tests` each add positive `stages.pm_docs.timeout` to their existing limit across `config.TimersFromRaw`, housekeeping, and deadline descriptions), never a waiting-for-approval state.
`ApprovedMergeResult.Paused` stays on the result for histories that
recorded it.

`mergelock:{project}` is acquired with `WaitForCancellation`. On a plain cancel
of the merge, the lock is released only when the `local` or `pr_approved` locked
activity ends -- with the cancelled outcome, a failure, success or its
StartToClose -- and the merge undoes its admission only after the lock child has
closed. The local leg heartbeats every 30s against a 300s `HeartbeatTimeout`:
the heartbeat delivers the cancel and catches a dead worker. The `pr_approved`
leg does not heartbeat, so a cancel waits for its PR merge to end.
A forced cancel releases `mergelock:{project}` without waiting for the locked
activity: the merge forwards `force-cancel` to the lock child it started,
by that execution, and the child stops waiting and closes.
`pm:{project}` does not wait: a cancelled caller returns at once.

Prefer FSM transitions over workflow singletons for per-workstream
serialization: FSM is synchronous, per-workstream and works across modalities.
Singletons are for cross-workstream or cross-project exclusivity.

Runner admission is the cross-project exclusion that is not a singleton: a
runner's slots are shared by every project placed on it, so they live on the
system database (`server/internal/runnerslots`), and every write to them -- an
admission at a run's boundary, a dispatch pass's `ClaimNext`, a release, and a
system config write that can change a capacity (`ChangeCapacity`) -- runs in
one `BEGIN IMMEDIATE` transaction there. Two admissions cannot take one free
slot, and none decides on a capacity already replaced. The transaction reads
only project databases, through the store's workstream reader; what decides
eligibility from the hold store is read before it (`slotEligibility`). The
boundary check that asks takes no admission lock, as for every hold. A
release that may race a later execution of the workstream -- an exit, a
dispatch pass or housekeeping that found a run closed -- names the
execution it is for, and the transaction compares it with the one that
asked last, so it never frees a slot that execution took over.

## Workstream execution admission

`api/workstream_execution.go` acquires `workstreams.execution_claim` with a
compare-and-set before a competing dispatch. The shared dispatcher carries the
request's claim into its Temporal execution; token-conditional request cleanup
and each workflow root's own clear as it reaches its end, which compares the
stored claim and its execution's chain, cannot release a later owner's claim. For a claim that names its run, Temporal
liveness of the exact execution the claim names (workflow id and run id,
through its continuations) retires a closed owner; the latest run of a shared
workflow id is never read for it. A claim with no run id yet (an unconfirmed
start) keeps its existing read. PR
watch is passive, human-review parks admit add-commit, and trusted activities
can hand off their own continuation. Recovery cancellation keeps its existing
hold checks without competing with the execution it is cancelling. Availability
reads the same claim refusal as admission; clients make no liveness decision.

`AddCommitRecordFailure` records failed add-commit outcomes and an unmatched
`plan_add` stop transactionally, publishing only after commit. The existing
housekeeping sweep checks runs that never entered a first substage against the
existing dispatch settlement bound. Its progress check and command-cancellation
fence commit together; it records a run failure and closes the exact Temporal
execution before releasing ownership. A recorded hold acknowledgement postpones
this check and resets the allowance on release. There is no new timer or setting.

## Workflow visibility and dispatch inventory

The following inventory preserves the earlier publish-path audit, not a claim
of current completeness or a new activity policy. In particular, implementing,
merging and provisioning now have JSON definitions (with the distinct enforcement
levels documented in WF), and PR create/push visibility is described in
[Current activity readers](#current-activity-readers). The older counts and
missing-path observations below must be read with those corrections.

A macro state is not atomic. This earlier control-flow inventory includes
cross-stage work as well as formal substages. `runner_stages` supplies timeout
policy; it is not itself the sub-FSM transition contract. The JSON definitions
and enforcement distinction are recorded in [WF](../WF.md#substage-sub-fsm).

| Macro state | Internal sequence | Where the order lives |
|---|---|---|
| `implementing` | preflight, breakdown, select, clarification_check, concern_triage, implement, test, review, qa_gate, commit | `runner_cycle.go` control flow |
| `merging` | acquire_lock, checkout, merge_attempt, pre_merge_tests, post_rebase_test, finalize / push_branch, create_pr, pr_merge, await_pr_approval | `workflows/merge.go`, `mergeflow/begin.go` |
| `provisioning` | resolve_base_sha, worktree_create, setup_hook, plan_generate, baseline_tests | `runflow/provision.go` |
| `resolving` | not a vocabulary -- see "interpolated" below | `mergeflow/resolve.go` |

`RunData.StageOrder` looks like the missing declaration but is not: it is
"the stages in the order the run entered them" (`snapshot.go:83`) -- an
observed breadcrumb written after the fact, not a contract anything is
checked against.

#### Pseudo-stages

Three distinct kinds, all of which put a value in the `stage` field that
the field's own vocabulary does not cover.

**1. Emitted but undeclared.** Four substages are emitted by
`setSubstage` and have no `runner_stages` entry, so no housekeeping
failsafe derives a bound for them:

```text
breakdown, concern_triage, implement, review
```

`implement` and `review` are the two longest-running things hashd does.

**2. Status words declared as stages (retired).** `starting` and
`stopped` described a lifecycle edge, not work being done, in the field
real stages use. Both values are retired: nothing writes either,
`runner_stages` does not declare them, and the schema migration clears
any residual `workstreams.runner_stage` stamp holding one. Historical
`stage_changed` rows keep them and read back unchanged. The claim window
between a run's claim and its first substage holds a null stamp: it is
busy by the live claim (see [The busy guard](../WF.md#the-busy-guard-structural-verb-lock)), has no timeout bound, and
nothing reaps it. The housekeeping sweep passes over a null stamp, and a
residual `starting` / `stopped` stamp, before timeout resolution, so the
claim window no longer counts in `swept` or `skipped_na` and a residual
stamp raises no invalid-timeout warning or error. The busy guard reads it
as no stamp too (see [The busy guard](../WF.md#the-busy-guard-structural-verb-lock)). The runner_stage cleanup producers (`mergeflow.ClearMergeSubstage`, the provisioning-failure clear in runflow, and the housekeeping leak repair) name the cleared stage and carry state `stopped`; `DeregisterRunner` now emits the cleared substage with state `stopped`.

**3. Interpolated prose.** `mergeflow/resolve.go` narrates through a
local `progress` closure (`resolve.go:76`) that emits
`StageChangedEvent{Stage: ...}`. Thirteen sites call it; six of them build
the value by concatenation or `fmt.Sprintf` rather than passing a
literal:

```text
resolve: rebasing onto <branch>
resolve: probing build ownership of N conflicted file(s)
resolve: conflicts in N file(s), agent resolving (attempt X/Y)
```

The cardinality is unbounded. No closed vocabulary can hold these, and
no consumer can key on them.

#### Silent phases -- work that should be a stage and is not

Only six files in the tree emit `StageChanged`: `runflow/substage.go`,
`mergeflow/substages.go`, `mergeflow/resolve.go`,
`eventbus/emit.go`, `api/agent_invocations.go`, `api/housekeeping.go`.

Everything else runs unannounced, including work that takes minutes:

| Silent | What it does |
|---|---|
| `mergeflow/pr_push.go`, `pr_create.go` | rebase onto base, then a push that runs the repo's pre-push hook |
| `mergeflow/pre_validate.go` | pre-merge fetch and rebase |
| `mergeflow/owned.go` | the ownership probe -- five or more full builds |
| `runflow/mergegate_regen.go`, `mergegate_rebase.go` | gate rebase, subsumption, regeneration |

These are stages in every sense except declaration: bounded units of
work with a beginning, an end, and a failure mode an operator needs to
see. They report nothing while they run.


### Dispatched operations and their visibility

Forty-three `Dispatch*` starters exist, across eighteen files -- `temporal/dispatch.go`,
`dispatch_adjudicate.go`, `dispatch_acamend.go`, `dispatch_recovery_answer.go`,
`dispatch_human_commit.go`, `dispatch_human_edit.go`, `dispatch_forge_sign_in.go`,
`dispatch_reset_worktree.go`, `dispatch_story_notes.go`, `dispatch_connector_events.go`,
`dispatch_stored_reference_check.go`, `dispatch_tracker_link.go`,
`dispatch_criterion_return.go`, `dispatch_automation.go`,
`dispatch_connector_watch_scan.go`, `dispatch_runner_access_stop.go`,
`dispatch_agent_tool.go` and `temporal.go`. Enumerate them with
`grep -rn "^func Dispatch" server/internal/temporal/`; an inventory taken from
`dispatch.go` alone misses twenty-four, including both adjudicator paths.

A dispatched operation is fire-and-forget on the wire but must never be
fire-and-forget to the operator (CLAUDE.md, **Dispatched Operations Must Be
Observable**). "Reports in-flight" below means the entity's state or
`runtime_status` shows work is happening while the workflow runs.

An unsettled `dispatching` claim is ownership uncertainty, not a failed activity
read (`fsm.ActivityProviders.Collect`). Detail, snapshot, list and dashboard
reads succeed and serve it as transitional `starting` (`api/transitional_status.go`).
`fsm.AvailableActions` and operator admission withhold/refuse competing actions
until the dispatch settles; the restart scan retains its refusal (`api/inflight.go`).
Parked Approve/Reject at `awaiting_human_review` remain eligible to continue their
existing run while an old progress marker clears. The dispatched workflow's own
stage transitions can still start and clear the claim; real probe failures still
fail reads. See [operator action boundaries](../WF.md#workstream-state-model).

A continuation keeps its story held and its runner slot. When an operation
continues as another on the same story with no person in between, the claim
transfer in `executionClient.ExecuteWorkflow` (`workDispatch.TransferExecution`)
moves the story's claim and its runner slot (`runnerslots.Store.HandOver`) to
the successor before its start and names its run once the start is
confirmed, so the predecessor's exit release and clear leave both to it. A
definitely refused start puts both back on the predecessor; an unconfirmed one
leaves both with the successor. A slot is given back only while the story
waits: for a person, for the forge, or for its turn to merge.

| Operation | Entity | Reports in-flight |
|---|---|---|
| `DispatchWorkstreamRun` | workstream | yes -- `runner_run_id`, landed by the run's begin before its first boundary, so a run waiting there for a slot on its runner reads `waiting` with the runner's load (`runnerCapacityHold`) and `capacity_wait` naming the runner, and its entry, in admission order, is in that runner's `queue` (`GET /runners/{id}`); Go on it answers that it is queued and dispatches nothing; a run that finds its PR merged on the forge archives inline, under its `finalize` stamp, so its `merged` workstream reads `running` while the run is open (`fsm.ArchiveActivity`): when its start pinned `run-archive-prepare-first` (`ArchivePrepareFirst`) beside `run-archive-chute-fifo` (`ArchiveChuteFIFO`), it prepares SPEC outside the merge and artifact locks before joining `mergequeue:{project}` without an elapsed limit, and runs the whole archive pass (`ArchivePhaseWhole`) inside the locks (reusing the checkpointed preparation when valid, replaying cleanly onto a moved destination, and regenerating inside the lock on a destination conflict, at most once per destination, stopping deterministically with `documentationConflictedTwice` on a second conflict); unpinned runs run only the whole archive pass inside the locks |
| `DispatchMerge` | workstream | yes -- transitional state; new-rule local/pr_approved attempts report `acquire_lock` while waiting indefinitely in per-project server accept FIFO order; queued cancellation withdraws, and the per-attempt upgrade marker keeps legacy attempts on their bounded wait; a new-rule archive stamps `finalize` on its `merged` workstream (reading `running` while its owner, `fsm.ArchiveActivity`, is open), prepares SPEC outside `mergelock:{project}` and the REQS/SPEC artifact locks before admission when pinned by `merge-archive-prepare-first` (`ArchivePrepareFirst`, selected only with `ArchiveChuteFIFO`), waits in `mergequeue:{project}` with no elapsed limit, and runs the whole archive pass (`ArchivePhaseWhole`) inside the locks (reusing the checkpointed preparation when valid, replaying cleanly onto a moved destination, and regenerating inside the lock on a destination conflict, at most once per destination, stopping deterministically with `documentationConflictedTwice` on a second conflict so `hashd merge <ws>` can re-run the archive; unpinned executions run only the whole archive pass inside the locks); the workstream reads `running` at `runner_stage` `pr_merge` while the locked PR merge waits out uncomputed mergeability, the wait narrated on `stage_changed`, and a wait that times out leaves a standing blocked `operation_result` notice; a merge that dies there is closed with its lock and returned to its admitted-from state by the housekeeping sweep or `hashd merge --abort` (`POST /workstreams/{id}/merge {abort:true}`); until then `GET /inflight` lists it under `human_stopped` rather than `items`, so a restart or stop does not wait on it (WF.md, **Restart in-flight inventory**) |
| `DispatchResolve` | workstream | yes -- transitional state; a resolve whose push the stale-base guard refused only because the base moved records an `ai_resolve` `continuing` notice naming the kept revision and the attempt, and continues, up to 10 times in a row: a runner-origin resolve returns to `implementing` and starts the ordinary run through `ResumeWorkstreamRun` with exact successor confirmation; any other returns to `pr_open` or `ready_to_merge` and starts a story rebase (`DispatchStoryRebase`) through the `hashd rebase <story> -y` admission. The 11th refusal records the stop, naming the kept revision and `hashd run` or `hashd rebase <story> -y`, as the standing failure and starts nothing; a continuation not confirmed started replaces the notice with a standing failure naming `hashd show` and that command. A completed resolve's ordinary run continuation (`ResumeRun`, or a scheduled FIX) that is not confirmed started -- a cancel after the resolve completed, a hold's refusal under a history from before the continuation boundary (`ContinuationHeldDiagnostic`; a current execution holds at `resolve-continuation-<n>` and dispatches after its release), or any other dispatch failure, which leaves the start unconfirmed -- is recorded by `RecordResolveContinuationStop` as a `resolve_continuation` standing failure carrying the dispatch's Diagnostic, never a run outcome with no run; it retires on the workstream's next `run_started` (`workflows.ResolveContinuationRunKey`) |
| `DispatchAddCommit` | workstream | yes -- transitional state |
| `DispatchPRCreate` | workstream | **no** |
| `DispatchPRPush` | workstream | **no** |
| `DispatchStoryRebase` | workstream | yes -- `runtime_status` probe of `rebase:{project}:{ws}` beside the publish probe, under its precedence; every availability row is withheld and admission refuses every verb on the workstream while it runs (`refuseWhileWorktreeOperationRuns`); its phases ride `stage_changed`; waiting at its first boundary for a slot on its runner, it reads `waiting` with the runner's load (`runnerCapacityHold`) and `capacity_wait` naming the runner, and its entry is in that runner's `queue`; a failure is a durable `story_rebase` operation result. Started by `hashd rebase <story> -y`, and by hashd itself, through the same admission (`Server.StartStoryRebase`), as the continuation of an AI resolve whose push the base moved under; that rebase (`AutoResolveConflict`) takes each conflict to the conflict agent at once instead of waiting for `rebase_resolve` |
| `DispatchPRWatch` | workstream | yes -- a standing observer rather than work in flight: each poll records `last_poll_at` and `next_poll_at` in the PR's `pr_watch` row, a poll that fails records its Diagnostic and failure count there, and its standing condition is a `pr_watch` operation result. Started by PR create, PR push, a merge dispatch and the housekeeping backstop. A watch stopped by `pr.watch.max_age` leaves a `watch stopped: PR idle N days` notice, and the backstop does not restart an ordinary idle stop; the same verbs start a fresh one, so no verb is re-offered. A renewable credential interruption persists on `pr_watch.credential_recovery_json` through that stop. The backstop checks the current owner and binding through `ssocred.ProjectedState`, the same credential key and current PR, lifecycle and watch enablement. Explicit reassignment and replacement credentials use the current owner's normal forge resolver; another owner or an unbound account cannot release the wait, and an unusable binding permits no fallback. Recovery uses `DispatchPRWatch` and `PRWatchPollNowSignal`, with normal holds and a fresh generation and snapshot after an idle stop. It retains recovery through dispatch/signal failures and a closing singleton execution until a successful poll establishes observation; PR verbs supersede it and lifecycle retirement clears it. Account-alert delivery is independent, and no merge or publication verb is re-offered. Its one dispatch is the archive (`DispatchMerge` with `forge_merge_id`) of a PR a person merged on the forge, once per `pr_merged_on_forge` record. Watch and merge-owned observations share one atomic lookup/create per workstream and `PRWatchKey` (`recordForgeMergeIn`); existing facts and identity win unchanged across concurrent observations and database reopen. The watch yields while merging; the owned runner-stage write keeps its command generation and assignment fences, and publishes after commit |
| `DispatchEdit` | story | yes -- workflow sets `editing`; an agent edit at Arc review instead reads `arc_proposal` at phase `editing` from the route's entry, published once the start is answered, with `arc_proposal_runtime` `running` while the edit run may be open under either form of its ID and `interrupted` once Temporal confirms it closed. Starts `edit:{project}:{number}`; refused while a legacy `edit:{project}:{story}` run is open |
| `DispatchPlanning` | story | yes -- workflow-side. Starts `plan:{project}:{number}`, recorded in `stories.data.flow_run_id`; refused while a legacy `plan:{project}:{story}` run is open |
| `DispatchPlanSplit` | story | **no** -- starts `plansplit:{project}:{number}`, refused while a legacy `plansplit:{project}:{story}` run is open, and the story's split is withheld while either form is open (`runningSplitRefusal`); queues for the project's planning slot (the `pm` section, kind `plan_split`); a split the autonomous size take requested (`AcceptProposal`) also accepts its breakdown when it lands |
| `DispatchArcProposal` | story | yes -- the story reads `arc_proposal` with the operation phase from the request write, queued in the `pm` section kind `arc_proposal`; the story, list and dashboard reads serve `arc_proposal_phase` and `arc_proposal_runtime` (`arcProposalRuntime`: `running` while queued/planning unless Temporal confirms no run of the operation's execution is open, which reads `interrupted`); the request publishes its reservation's `story_changed` only after the start is answered. Every route that reserves an attempt dispatches it through the shared `dispatchArcProposalAttempt`, and the input carries the attempt kind (`initial`, `revision`, `retry`, `resume`); a definite start failure moves that attempt alone to `failed`. The request route with guidance (`reviseArcProposal`) is the second dispatcher, of a `revision` attempt, through the same dispatch. The retry route (`retryArcProposal`) is the third, of a `retry` attempt: the retry attempt reads `queued`/`planning` with `arc_proposal_runtime` `running`, and the `Retry` row is withheld while the `arcproposal` workflow is open. The answer routes' Arc handler (`answerArcRound`) is the fourth, of the `resume` attempt the answer completing a question round elects: it reads `queued`/`planning` with `arc_proposal_runtime` `running` like any attempt, and a completing answer is refused while the `arcproposal` workflow is open. Each started run gets one close observer (`observeArcProposalClose`, re-armed at startup for every run still open by `RearmArcProposalCloseObservers`), which publishes one live `story_changed` frame with no `events` row once that exact run closes, so clients re-read the rows the open run withheld |
| `DispatchArcDecision` | story | yes -- dispatched by the approval (`POST /stories/{id}/approve` on its Arc branch), whose write moves the operation to `applying` before the start; the `approve_arc_proposal` row is withheld while the application may be running and offered again only as the retry once the runtime reads `failed`; the story stays `arc_proposal` at phase `applying` while the run applies the approved proposal; its reads serve `arc_proposal_runtime` (`running` while an `arcdecision:{project}:{number}` run -- or a legacy `arcdecision:{project}:{story}` one started before the move to the number -- whose memo names the operation's execution and applying attempt may be open, `failed` once Temporal confirms none is -- except inside `arcDecisionStartWindow` after the applying write with no failure recorded, where the run may not be started yet and reads `running`); refusals and exhausted retries land on the operation's `decision_diagnostic` -- on an `approved` operation too, whose REQS write is then owed (`reqs.RecordArcProposalApprovedFailure`, cleared by the run that finishes it), and that run fails; a run whose record the operation's fence refused fails as well, so none completes with no phase -- and each child's release on its `child_story_ids` record |
| `DispatchScopeAdjudicate` | workstream | **no** -- `GET /workstreams/{id}/adjudication` reports `running` from the `adjudicate:{project}:{ws}` execution; a run that ended without a ruling (launch refused on configuration, or a judge call that failed) reports its Diagnostic in that read's `refusal` field |
| `DispatchAcAmendmentDerive` | story | **no** |
| `DispatchAcAmendmentApply` | story | **no** |
| `DispatchRecoveryAnswer` | workstream | yes -- `runtime_status` probe |
| `DispatchDocs` | project | **no** |
| `DispatchDiscovery` (fresh or resume) | project | yes -- `/plan/status` reports the active `discovery:{project}` singleton in `in_progress`. The scan runs on one runner chosen for the requester before dispatch (`chooseStoryRunner`), as for detect and describe, carried in `DiscoveryInput.RunnerID`. Both agent legs run on that runner: each scan launch, plain or resumed, is a story-less agent stage call (`pm_discovery`), and each tech-tree launch -- resumed on the scan's session, its cold fallback, every redraft -- is one too (`tech_tree`, runner from `DiscoveryTechTreeInput.RunnerID`). A runner lost mid-scan fails the run naming the runner, with no resume session; one lost during the tree keeps the saved suggestions and completes with a `tech_tree_notice` naming the runner |
| `DispatchDetect` | project | **no** -- progress rides `detect_started` (naming its agent, at each attempt's agent start, as `pm_describe_started`, with `ends_in_seconds`, the time left until the activity's deadline, which a waiting command's wait outlasts since a timed-out attempt is retried within it) / `detect_file_read` / `detect_completed` keyed by detect ID. A registered repository's detection (`repo edit --suggest`, `project interview --suggest`) runs on one runner chosen for the requester before any start is recorded (`chooseStoryRunner`), as a story-less agent stage call (`ForwardAgentStage`) on the requester's clone at the default branch, attempted once, and is finalized as failed naming the runner when that attempt ends without a completion; the add-project wizard's detection runs on the server and records any terminal failure, once its retries are spent, as a failed `detect_completed` carrying its Diagnostic |
| `DispatchPMDescribe` | project | partial -- launches on one runner chosen for the requester before dispatch (`chooseStoryRunner`), as a story-less agent stage call, attempted once; a multi-repository project's step reads the view there of every registered repository whose status is not `ignore` |
| `DispatchPMDescribeProject` | project | **no** -- progress rides each step's `pm_describe_started` (naming its agent and `stages.pm_describe.timeout`) / `pm_describe_file_read` / `pm_describe_completed` (ok, or the error its warning records), keyed by the step's describe ID with `parent_describe_id` the run's, then the aggregate `pm_describe_project_completed`. A registered repository's describe (`repo_name`) launches each step on one runner chosen for the requester before dispatch, which forwards each file read as a progress entry; the add-project wizard (`root_path`) launches on the server |
| `DispatchDirectivesEdit` | project | in-flight reported by the `directives_edit_started`/`directives_edit_completed` pair (`POST /directives/{level}/ai-edit`); the singleton is per level -- `directivesedit:{project}:{level}`, `directivesedit:{project}:workstream:{ws}` -- and the proposal persists nothing until the operator confirms the save. A global or project edit launches on one runner chosen for the requester before dispatch (`chooseStoryRunner`), as a story-less agent stage call (`pm_edit`), attempted once, and its terminal failure names the runner. A workstream edit launches the same call on the story's assigned runner as the story's owner, refused at dispatch as the owner's other work there is (`refuseWhileRunnerOffline`, then `admitPlacementDestination`); the call holds only while the story stays on that runner, checked when it starts and again when its final answer is in (`runnerAgentStage.Recheck`), so a story moved mid-draft fails the edit naming the runner. The server launches no agent for a directives edit |
| `DispatchHumanCommit` | workstream | partial -- the commit action reads "already running" from a `humancommit:` probe; the workstream reads reserved |
| `DispatchStoryNotes` | story | **no** -- the story's stage does not move; each delivery writes a `story_note` timeline row when it starts and when it lands, and unconfirmed notes an `operation_result` failure |
| `DispatchLandingEvidence` | project | **no** -- the change has already merged and nothing moves; `stageLandingRecords.Landed` marks a landing's first record due (`landing_evidence_due`) and fixes its unsigned statements (`landing_evidence_statement`, `Server.fixLandingEvidence`) in its transaction, then dispatches one `evidence:{project}:{landing_event_id}` run off the landing call, keyed by its `merge_landed` row; only a due landing is dispatched, a start while the landing's run is open is refused as already started and a closed run refuses none, so one recorded before the upgrade is never dispatched, and `DispatchDueLandingEvidence` dispatches at server start every landing a shutdown, a crash or a run whose write and failure record both failed left due. The run signs the fixed statements, reading no live state, and keeps them in `landing_evidence` (`Server.WriteLandingEvidence`, retried under the infra-only policy); an export refusal is recorded in the landing's transaction, and a write that fails after its retries or a failed dispatch is recorded, once per landing and under the same retry policy, as a `landing_evidence_failed` row on the story with its Diagnostic |
| `DispatchConnectorEvents` | story | **no** -- the story's stage does not move; one `connectorevent:{project}:{number}:{kind}:{occurrence}` run per committed milestone delivers it once to each attached connector that subscribed to its type (`publishConnectorEvents`, after the milestone's notes), and every delivery that did not succeed is recorded as an `operation_result` failure on the story (`RecordConnectorEventFailures`) |
| `DispatchSlackChannelPost` | story | **no** -- the story's stage does not move; one `slackchannel:{project}:{number}:{kind}:{occurrence}` run per committed milestone whose kind the project selected posts its one line once to the project's stored `slack.channel` (`publishSlackChannelPost`, decided in `DocumentStoryMilestone` whatever the story's attachments, and only while the server holds a Slack connection), and a post that did not succeed is recorded as a failed `slack_channel_post` `operation_result` on the story carrying Slack's code (`RecordSlackChannelPostFailure`) |
| `DispatchStoredReferenceCheck` | workstream | **no**, deliberately -- the check is advisory and the run it belongs to already reads `running`, so it sets no `runtime_status` and withholds no verb. One `refcheck:{project}:{run_id}` run per run, started beside `RunnerBeginRun` without holding it up, and reading nothing for a run whose check is already recorded (below); its finished result is the workstream's `stored_references_reported` notice, and a check that fails, is cancelled or cannot be started records every reference it would have checked as could not be checked, with the reason |
| `DispatchTrackerLink` | story | yes -- a run with no ref first finds the tracker story tagged for the story, else creates it (`FindOrCreateTrackerStory`, the owner's account, no fallback); the story's `link_tracker_story` row and its `connector_links.trackers` link and create state are withheld while `tracker-link:{project}:{number}` is open (`runningTrackerLinkRefusal`, runningSplitRefusal's bounded probe, run last and only when link would otherwise be offered); the outcome is a `tracker_link` operation_result on the story, a failure standing as a current error, and either one emits `story_changed` |
| `DispatchCriterionReturn` | story | yes -- a draft's `descope-ac` marks the story with the preparation (`criterion_return: {preparing: ...}`, its execution ID) before it starts `criterionreturn:{project}:{number}`, which queues in the `pm` section kind `criterion_return`; the story read serves the mark as `criterion_return_preparing`, `update_criteria` is withheld, every criteria change refused and every forward move (approval included, through `storyContentQuestionsRefusal`) refused while it stands, and a repeated descope of the same criterion answers with the open workflow instead of starting a second agent. A start that fails leaves the mark; once no run is open past the start window (`arcDecisionStartWindow`) the detail read serves `runtime: interrupted`, the `update_criteria` row is offered with a note, and descoping the same criterion or another starts afresh with a new execution (`startCriterionReturn`), reading REQS as it stands so prose an interrupted attempt already returned is not returned twice (`criterionReturnInterrupted`). The run's memo names its execution (`temporal.CriterionReturnExecutionMemo`): a start that collides with an open run answers as started only when that run is the same preparation, is refused with the mark's start window released only when the run is confirmed to be another preparation's (`criterionReturnCollided`), and a run that cannot be read answers 503 with the mark unchanged. Its `pm_criterion_return` stage runs the planner on the story's assigned runner, admitted at dispatch (`planningPlacement`, before the mark is written) and checked again when its section begins (`PlanningRunnerOffline`, a failed outcome naming the runner); the planner's agent call reports its own `stage_changed` (`pm_edit`). The outcome is a `criterion_return` operation_result on the story naming its execution, recorded once, in the same write as a failed preparation's mark removal -- a failure standing as a current error -- and with `story_changed`; the finishing write (`Server.ApplyCriterionReturn`, or `Server.BeginCriterionReturn` for a landed release) writes any returned prose directly to REQS through `reqs.ReconcileSplitScope`, descopes the criterion, records `ReturnRecorded` or `ReturnNoText` and removes the mark, and a leg whose result was lost after that write is recorded as its success. `hashd story descope-ac` waits for the outcome, reading the story on each matching `operation_result` frame and on its poll interval, and reports a failure from the story's event history, the `criterion_return` operation_result naming the execution its dispatch returned (`flow_execution_id`); the leg rechecks `canChange` as the requester before the planner runs. |
| `DispatchConnectorWatchScan` | tracker watch | yes -- `scan_running` on `GET /connectors/{name}/watch`, read from the open `connectorwatchscan:{project}:{connector}:{owner id, 0 for unowned}` workflow under the bounded Temporal probe; a probe that cannot answer fails that read with its Diagnostic rather than reporting no scan. Started by each housekeeping sweep for every watch that is on (`EnsureConnectorWatchScans`); a scan already running holds the ID, so the sweep's start is refused and not counted as an error. What the scan created is the watch's `last_scan`. A failed or refused scan reports a durable `operation_result` that alerts the watch's owner; the next scan that ends without failure clears it |
| `DispatchForgeSignIn` | credential key | yes -- the attempt's phase served by `GET /forge-sign-ins/{host}` (`tenant_lookup`, `trying_held_account`, `awaiting_browser`, `awaiting_device_code`); every failure is recorded on the key with its Diagnostic. Its ID, `forgesignin:{owner id, 0 for unowned}:{credential key}`, starts with `TERMINATE_EXISTING`, since a new login replaces the key's attempt |
| `DispatchForgeSignInRedeem` | credential key | yes -- the attempt reads `redeeming` from the staged completion until it is `bound` or `failed`. Its ID, `forgesigninredeem:{owner id, 0 for unowned}:{credential key}:{attempt id}`, is the attempt's own, so a completion staged while the start run that published `awaiting_browser` is still closing does not collide with it; a second redemption of the attempt is refused, running or closed |
| `DispatchAutomation` | workstream | yes -- `runtime_status` probe of `automation:{project}:{workstream}:{action}` (`automationAliveForWorkstream`) reads `running` while the run is open, at every stage including `merged` and `closed` (`fsm.LiveAutomationRuntimeStatus`, applied to the reported status only), and each phase (resolving the owner's credential, reading the PR, reading its checks, re-running each check) rides `stage_changed` with state `progress` (`eventbus.StageProgress`), which no interrupted runner's identity anchors on; the standing errors the automation acts on stay, because an automation never retires them. `requeue_build` runs as a read-only plan (retried) and a single-shot re-run budgeted for exactly the checks the plan found, which reads the PR and its checks again and re-runs a planned check only while it still stands failed under the planned run identity and every `when_ready` gate still holds; at the condition's head only, with the credential of the user the run was dispatched to act as and only while that user owns the workstream (`automation.owner_changed` otherwise). Every outcome, an action activity that ended in an error included (`automation.no_outcome`), is an `automation_run` record linked to the workstream, written by a retried activity once per workflow run (the row's `run_id`); before the re-run the same activity stores the run's claim, an `automation.no_outcome` record marked `stage = 'claim'` that consumes the unit; it is written without its project and item columns, so it is never published and no timeline, log or feed serves a run still acting as failed, and only the unit's history and the waits it retires match it on its data. The run's record replaces it in place, taking those columns and the next event id so readers that follow events by id still see it (`CompleteAutomationRunClaim`), so a record that cannot be stored leaves the unit consumed; each housekeeping sweep of the project serves a claim whose own run is no longer open as the run's record through the same in-place replacement (`reconcileAutomationClaims`, from the stored claims, whatever the automation's config, the item's head, conditions or stage now are), so the unresolved outcome reaches the workstream's timeline, the automation's log and the bus |
| `DispatchAgentTool` | runner agent tool | yes -- `POST /runners/{id}/tools/{agent}/update` starts `agenttool:{runner}:{agent}` for the runner's manager (`AuthorizeRunnerManage`) on a connected runner, for an outdated tool whose installer is proven. While it is open, the person's runner read (`GET /runners/{id}`, `GET /runners`) serves the tool's `operation` with its phase (`waiting for N running stages`, then `updating <agent> through <installer>`) and offers no `action`; the route refuses a second. Each step is a `runnerconnect.ForwardedRead` agent-tool kind naming only the agent, the action, the step and the operation: the runner proves the owning installer from its own declaration, holds every new stage back (`Dispatcher.holdTools`, released at the run's end, on `release`, and with its connection), waits for its running stages without a timer of its own, and runs that installer's update, or hashd's own install into its tools dir, as its user. Only the installer's run is bounded, by `timeouts.agent_tool_install`. Progress and the outcome are `runner_changed` rows keyed by the `runner_id` and `agent` columns; the read serves the newest as the phase or `last_outcome`, a failure with its Diagnostic. The runner then observes its setup again and reports fresh facts |

**The stored-reference check.** Once per run, each stored reference the story
reads -- the newest capture of each live link of the story, chosen as a stage
prompt chooses it -- is checked against its item's current change value
(`api.Server.CheckStoredReferences`, through `callerReadHost` with the story
owner's account, or the project's for a project connector) and recorded as one
`stored_references_checked` event (WF.md, **Stored-reference notice**).
`ActivityHost.RunnerBeginRun` starts the wired `StartStoredReferenceCheck` hook
after `runflow.RegisterRunner` on every begin whose claim was not refused, which
is where `run_started` is first recorded, so `WorkstreamRunWorkflow` carries no
command for it. The hook runs beside the begin, not in it: the begin returns
without waiting on the engine's start or on a failed start's fallback record,
and the hook runs on a context detached from the begin activity's cancellation,
bounded as one connector host read is (`storyNoteDeliveryOptions`). It
dispatches `StoredReferenceCheckWorkflow` under `refcheck:{project}:{run_id}`
with `WorkflowExecutionErrorWhenAlreadyStarted` and
`WORKFLOW_ID_REUSE_POLICY_REJECT_DUPLICATE`: a re-begin of the same run
(continue-as-new, retry, resume) while the engine still holds the check is
refused as a duplicate and that is ignored. Any other start failure is logged
and recorded, best effort, as every reference the check was to read could not
be checked, or, when those cannot be chosen either, as the workstream could not be
checked (a record-level `not_checked` reason, with no reference guessed at). The run's
outcome, stage, `runtime_status` and `available_actions` do not depend on the
check. The workflow first reads its plan (`PlanStoredReferenceCheck`, bounded
as one connector host read is, `storyNoteDeliveryOptions`, since it reads the
connector declarations): when the run's `stored_references_checked` record
already exists, looked up by the indexed run id, it reads and writes nothing,
so a run resumed after the engine dropped its closed check is not checked
again. Otherwise the plan carries the references the check is to read --
none, with no declaration read, when the workstream has no versioned capture -- and
the check reads exactly that selection, one single-shot activity per connector,
each bounded as one connector host read is (`storyNoteDeliveryOptions`), side
by side -- each read is its own host subprocess, with its own account and no
shared cache -- so it takes as long as its slowest connector, not the sum, and
a connector whose read reaches that read's own bound is could not be checked.
A connector that finishes keeps its results, an exclusion's nothing included,
when another fails or the check is cancelled. The record activity, bounded by
`storyNoteRecordTimeout`, runs on a disconnected context and reads no
connector declaration, so a failed or cancelled check is still recorded, each
reference of a connector that did not finish could not be checked with the
reason, beside the finished connectors' results, and a failed plan as the workstream
could not be checked. A connector the read finds removed,
without `READ_VERSIONS` or with a refused declaration -- in the catalog,
in the host's `account_destinations` answer (`excluded`) or in the host's
`read_versions` refusal (`connector_host.versions_excluded`) -- has no result.

**The live tracker-state read.** `GET /stories/{id}/tracker-states` reads,
synchronously and only while the story is Already Done, the state each linked
tracker item reports now: the story's `story_attachments` rows of its connected
trackers, the items the story read lists as tracker links
(`api.Server.storyTrackerItemStates`). It goes through the stored-reference
check's path -- one `read_versions` call per tracker (`readStoredVersions`,
`callerReadHost`), with the story owner's account (the solo stand-in,
`connectorWorkOwner`) or the project's for a project connector, under the
connector host's own deadline -- and answers each item's state in the
tracker's word, or not checked with the reason in full: an unassigned story's
personal connector, a refusal, a timeout, a missing answer, an exclusion
(which here drops nothing), or an answer that names no state. Any other status
reads nothing and returns no items. It is deliberately not a dispatched
operation: it stores nothing, records no event, sets no `runtime_status` and
starts no workflow, and a viewer that goes away discards its answer. The story
read, `available_actions` and every story move neither wait on it nor read
it.

**New-form derivation of story workflow IDs.** The seven story-keyed families
-- `plan:`, `edit:`, `plansplit:`, `arcproposal:`, `arcdecision:`, `storynote:`
and `connectorevent:` -- each have a new form beside the legacy one. It keeps
the family's prefix and its non-story segments, and its story segment is the
story's stored `stories.number` in plain decimal without padding:
`plan:{project}:176`, `edit:{project}:176`, `plansplit:{project}:176`,
`arcproposal:{project}:176`, `arcdecision:{project}:176`,
`storynote:{project}:176:{kind}:{occurrence}` and
`connectorevent:{project}:176:{kind}:{occurrence}`. It is computed from the
loaded record's `stories.number` (`db.Story.StoredNumber`), never from the text
a caller supplied, by the `*NumberWorkflowID` builders beside each legacy
builder (`PlanningNumberWorkflowID` beside `PlanningWorkflowID`, and so on, in
`server/internal/temporal/dispatch.go`, `dispatch_story_notes.go` and
`dispatch_connector_events.go`; the segment is `temporal.StoryNumberSegment`).
`DispatchPlanning`, `DispatchEdit`, `DispatchPlanSplit`,
`DispatchArcProposal`, `DispatchArcDecision`, `DispatchStoryNotes` and
`DispatchConnectorEvents` start only the new form, keyed by the number the caller passes from the story record it loaded;
the workflow input keeps its textual `StoryID`. Each starts through
`startStoryWorkflow` (`story_workflow_id.go`), the both-forms gate: it
describes the same operation's legacy-form ID first, refuses an open
execution there with the `WorkflowExecutionAlreadyStarted` error a same-ID
conflict gives (so every caller's refusal is unchanged), and refuses a
describe that fails other than not-found as a Diagnostic
(`dispatch.legacy_form_unconfirmed`) rather than starting. A record with no
stored number is refused (`dispatch.story_number_missing`). Where the start
options carry `WORKFLOW_ID_REUSE_POLICY_REJECT_DUPLICATE` -- the
`storynote:` and `connectorevent:` families, which refuse a second
execution of an occurrence after the first has closed -- closed counts: a
legacy-form execution of the same kind and occurrence in any status, open or
closed, refuses the new-form start with the same
`WorkflowExecutionAlreadyStarted` a closed duplicate of one ID gives, so
`documentStoryMilestone` and `publishConnectorEvents` still read it as
already documented and an occurrence documented before the move is not
documented twice. A different occurrence has no legacy execution and starts. The paths that
address a planner run probe both forms through `liveStoryWorkflow`
(`server/internal/api/dispatch_engine.go`), new form first and, for
planning, the stored `flow_run_id` before either (`storyPlanningWorkflowIDs`):
the story cancel route and `cancelPlannerCall`, the plan retry probe, the
approve and forced-accept in-flight checks, `classifyPlanningDispatchFailure`,
`planningWorkflowMaybeAlive`, the Arc source-edit housekeeping recovery, the Arc proposal read's editing leg, and
`runningSplitRefusal`, which gates the split offer. The paths that address an
Arc proposal or Arc decision run probe both forms, new form first, through
`openArcExecutionAnyForm` (`server/internal/api/story_arc_proposal.go`), which
returns the open run's memo as well: `RearmArcProposalCloseObservers` (which
matches either form through `ParseStoryWorkflowID`),
`settleArcProposalStart`, `arcProposalCancelledDuringStart`,
`openArcProposalRefusal`, `cancelArcProposal` (through
`cancelArcProposalRun`), `arcProposalAliveProbe`, `approveArcProposal`,
`settleArcDecisionStart` and `arcProposalExitAvailability`. Their IDs derive
from the stored number, so the retype an Arc approval applies leaves the
decision run's ID, and any run started before the retype, where they were. A stored legacy
`flow_run_id` is never rewritten. Readers understand both: `temporal.ParseStoryWorkflowID`
splits an ID read for a named project into family, project, story segment and
remaining segments, and reports the story segment as a new-form number (all
decimal digits, read with `strconv`) or a legacy textual ID. The project is
the caller's because project names may carry colons and an occurrence is free
text. `StoryFlowWorkflowIDs` lists both forms of the five per-story IDs for a
story with a stored number. `FlowRunTags` gives either form the same tag
family; a new-form tag names the story's stored ID only when the caller
passes the loaded story record (the flow status read does), and otherwise
names the number segment. The restart inventory's project-wide query
matches both forms by prefix. `ScanFlows` attributes a new-form execution to
the stored ID that `FlowDeps.StoryNumbers` (the entity scan's
`Inventory.StoryNumbers`) maps its number to, and to the number segment as
written when nothing maps it. The engine janitor (`entityReclaimable`) looks a
new-form story up by project and stored number (`GetStoryByProjectNumber`) and
a legacy one by textual ID, under the same disposition rules for both.

`POST /plan/discover` with `resume: true` (`hashd plan discover --resume`)
resolves only the latest discovery run's failed or killed session and carries
it in `DiscoveryInput.ResumeSessionID`. It uses the same `discovery:{project}`
singleton, stage timeouts and in-flight report as a fresh dispatch. A missing
run, a running or successful latest run, or a failure without a session is
refused without clearing the tech tree or recording a dispatch.

A `DispatchWorkstreamRun` run whose merge-ready reconcile finds its open PR
not carrying the branch leaves the workstream at `ready_to_merge` rather than
`pr_open` (or in the PR state it already holds); in autonomous mode it
publishes the branch -- after the merge gate's full test passed in a
review-first run, before final review in a gate-first one -- re-running the
all-complete leg on the new tip when the publish rewrote the branch, and in gatekeeper and supervised the operator's
`hashd pr push` does. The publish is a leg of the run, not a `DispatchPRPush`: it runs the `PRPush`
activity under `PRPushWorkflow`'s deadline (`prPushActivityOptions`) with the
run as its claim owner, so it reports in flight through the run's
`runner_run_id`, records its success and failure on the same `pr_push`
operation_result rows as the verb, and a failure ends the run `failed` at
`pr_fold_publish` at `ready_to_merge` with help naming the push (WF.md,
**PR-state reject fold publish**).

The same run's all-complete leg runs final review before any merge-gate work
(WF.md, **Order of the all-complete leg**; version
`final-review-before-merge-gate`, pinned at workflow run start).
The reconcile runs with no
substage stamped, the run's claim alone reporting it in flight; the hold
between the merge gate and final review follows, then `runner_stage`
`final_review` for the review. An approve holds before the merge gate (the
same boundary and hold-failure handling as the leg's other uses of it), then
stamps `merge_gate` (`RunnerSetSubstage`) for the gate's entry heal, its
prepare phase (a rebase, the build only after it, the gate's own commits) and
the dirty check, and again for its verify phase (the one full test), so the
run reads `running` throughout with the substage it is in. A nit-only
dismissal proceeds as an approve; other verdicts leave through their existing
exits with no rebase, build or test.
After the verify phase passed and the approval is current, the run publishes
to an open PR exactly the revision the full test passed
(`PRPushInput.TestedHead`): the push decides from the branch as the gate left
it and pushes nothing when the branch or its base moved after the test
(`PRPushOutcome.Untested`), and the run then goes round through the gate
again. The gate runs with
the workstream already at `ready_to_merge` or its PR state;
`no_active_work` keeps merge and PR create refused until the run releases.
Its exits route as the gate's (`RunnerMergeGateExitState`). The run is marked
passed, and `run_complete` (`ready_to_merge`) sent, only after the verify phase,
the dirty check and heal, and a `RunnerFinalReviewCurrency` read
(`review.FinalReviewCurrencyOf`) that finds the approval current for the
verified branch; a stale one patches the run blocked at `merge_gate` and goes
round to the next cycle without announcing, and an unreadable one fails the run
at `merge_gate`. The run pins its order at start,
keeps it across continue-as-new (`WorkstreamRunInput.LaneOrder`)
and hands it to every cycle child (`RunnerCycleInput.LaneOrder`), whose
test stage defers the test command of the final planned commit and of every
FIX (`TestStageInput.DeferTest`). A run started before that
version runs the gate's prepare phase before final review and its verify phase after an
approve (version `review-before-merge-gate-verify`), its review told the tip
is the gate's (`GatePrepared`); a history before that runs the whole gate
first. Each replays its order.

The engine janitor's archive re-run is a `DispatchMerge` of a `merged`
workstream through the same `dispatchMergeRequest` as `hashd merge`, so every
admission, gating, singleton and failure-reporting rule applies. The janitor
decides it holding the project lifecycle lock (`tryLockProjectLifecycle`, a
held lock leaving it to the next sweep) and dispatches inside that hold, after
reading the standing stop again with the archive owner closed. It publishes
exactly when the failed archive did (the stop's `archive_push`), and its
budget row is written in the admission transaction. In flight it reads
`runtime_status` `running` from the archive owner's liveness (the merge
workflow), the merge rows are withheld while it runs, and its
`archive_rerun_dispatched` `engine_cleanup` row on the workstream timeline
names the failure it re-runs. The janitor re-runs a `retryable` archive
failure once; a `deterministic` one, the re-run's own failure (its stop
carries `archive_retry_of`) or one still standing after the re-run ended gets
one needs-the-operator `blocked` event linked to the workstream and its story
instead. Both are keyed on the failure's events id (`failure_event_id` on the
row), so a later sweep over the same failure does neither again. The rule is
WF.md, **Unfinished archive**.

The same `sweepUnfinishedArchives` discovers canonical forge observations and
reads durable `merged_dispatch_refused` evidence even when the watch no longer
polls and the workstream has not reached `merged`. With the project lifecycle
lock held and archive liveness confirmed closed, it rechecks the current PR's
canonical record, person backing or hashd auto-merge authority, workstream state,
completion, personal admissions and automatic receipts. An initially admitted
archive, unattended merge, completed archive or closed workstream is excluded;
contention, active merges and uncertain liveness defer the decision.

The retry uses `dispatchMergeRequest` with the story owner and original
`ForgeMergeID`. Its single `archive_rerun_dispatched` receipt names
`forge_merge_id` and commits through `RecordAdmission`; pre-admission refusals
update typed watch evidence without consuming it. Startup failure after
admission consumes it. An admitted attempt ending unfinished gets one durable
`blocked` escalation linked to the workstream and story, naming the forge record
and `hashd merge <STORY>`; the diagnostic retains that record ID for idempotency.
Personal admission supersedes automatic recovery even if startup fails. This
record is recognized before ordinary failure settlement, including credential
continuation, so a new stop cannot renew the allowance. Recovery outside this
family retains its existing failure-based rules.

`DispatchResolve` does not take `mergelock:{project}`. Its workstream stays
`resolving` until the resolve's rollback (or its own exit) moves it, and on a
plain cancel that rollback waits for the running attempt or recovery activity to
end; a forced cancel rolls back at once.

`POST /flow-runs/{id}/cancel` takes an optional `{"force": bool}` body. Without
it, a merge or resolve cancel waits for the running git work: the merge lock and
the workstream's admission are released when that work ends, and the response
says a stop was requested. A plain cancel of a run (`run:`) likewise waits for
its running agent stage, and then the run writes its row and releases its own
runner claim and stamp. `force: true` cancels the run and then sends
`force-cancel` to the same run (one describe names the run for both calls), so
the lock and the admission are released at once; a failed signal leaves a plain,
waiting cancel. On a `run:` handle the force acts only while the run waits on
its running agent stage (implement, test, review, breakdown, partial breakdown
or final review): the run closes at once without waiting for that stage, which
may keep running until its next heartbeat, and writes its row and
`run_cancelled` with the forced-interrupt diagnostic and releases nothing,
leaving its runner claim and stamp for the housekeeping sweep. A run anywhere
else finishes as a plain cancel. Force applies only to `merge:`, `resolve:` and `run:`
handles; any other kind is refused (`dispatch.cancel_force_unsupported`) before
any engine call. Both plain and forced cancels refuse with 409
(`dispatch.cancel_not_running`) when nothing is running under `id` — whether
`id` never existed, has closed, is not a workflow handle, or closed between
describe and `CancelWorkflow`. The route's plain path goes through
`cancelFlowRun` / `cancelRunningDispatchedWork`, while `CancelDispatchedWork`
wraps that helper to keep treating not-running as success for its other
idempotent callers (`cancelStoryRebase`, `cancelArcProposalRun`).

`POST /stories/{id}/cancel` on a drafting or editing story closes the story's
`plan:` or `edit:` run through `closePlannerRun`, which closes it by
`closeAdmittedRunExecution`, cancelling the described run only while the
story still admits it, and restores the story only after that close is
confirmed and the run holding the story closed Canceled. A queued story's
cancel closes `plan:` through the same `closePlannerRun` admission, bound to
the queued handoff it admitted, before it abandons the story.

Eleven of twenty-one report nothing at the entity level. That is two different
situations and the column flattens them.

Project-scoped operations have no FSM state to report into -- a project is not
an entity with a status -- so nothing about them appears where an operator
looks for a workstream or a story. They are not, however, invisible to the
system: `ProjectFlowVisibilityQuery` matches `discovery:{project}` and
`docs:{project}` alongside the entity-scoped prefixes, so a running discovery
or docs generation is answerable from Temporal visibility, and `--running`
narrows it to live executions. What is missing is a surface that asks, not the
ability to answer.

Entity-scoped operations that report nothing are the worse case: the entity
exists, has a status field, and stays silent -- so the operator reads a
workstream that looks idle while a workflow is running against it. Those are
the rows to fix first.

The two adjudicators sit in this gap. `scope_adjudicate` is operator-invoked
(`hashd workstream adjudicate`) and `adjudicate` is a runner stage with its
own `stages.adjudicate.timeout`, whose judges stamp `adjudicate_test`,
`adjudicate_build` or `adjudicate_review`; the substage is visible through the
runner's own liveness, the operator-invoked ruling is not.

A scope judge run that ends without a ruling still reports why. A launch
refused on configuration and a judge call that failed both end the activity
with a non-retryable typed error (`prelaunch_refused`, `scope_judge_failed`)
carrying the Diagnostic as its details, since the concrete error type does not
survive the activity boundary; neither writes a ruling row. The adjudication
read describes the latest execution of `adjudicate:{project}:{ws}` and, only
when it has closed, decodes that execution's failure
(`workflows.ScopeJudgeRunDiagnostic`) into the body's `refusal` field, beside
the earlier ruling in `adjudication`. A running or later completed judge
supersedes it. `hashd workstream adjudicate --wait` returns that Diagnostic as
its error; a failed call's title reads `The scope judge could not run:
<reason>`, and the retry is to invoke the command again.

Liveness does not have to be remembered at each dispatch site. Workflow IDs are
deterministic singletons, so `DescribeWorkflowExecution` answers "is an
operation in flight for this entity" without any marker -- every hand-set
transitional state is a cache of that, and a call site that forgets to write one
is invisible.

### Which arrows a client can pull

In Team mode, `canChange` is the ownership decision: unassigned stories are
open, and a linked workstream inherits its story's owner. `ownershipMiddleware`
runs it after authentication and protocol scoping, before any mutation handler
(including forge auto-merge withdrawal and workflow cancellation). Entity paths
resolve generically; exceptional body/query addresses are listed beside the
middleware. Assignment remains open-grab; run and runner protocol credentials
retain their own authorization. Solo bypasses ownership enforcement.
Acceptance and draft approval repeat `canChange` on the story read under the
write lock before changing its owner, so an intervening assignment is preserved.
The same decision filters server action rows and serves `owned_by` with the
complete `ownership.not_owner` Diagnostic and its structured assign step.

Story and workstream operator lists also carry endpoint capabilities for
existing offers that do not have their own FSM edge. Ownership filters the
completed list, including every question-specific row; a non-owner can read
the rows and their refusal but none is available.

| Offer | Availability row | Endpoint |
|---|---|---|
| Retry story planning | existing `retry` | `POST /plan/retry` |
| Edit a story | existing `start_edit` (admitted from `draft`, `draft_failed`, `already_done`, `approved` and `pending`; `story_has_no_workstreams` guards only `approved` and `pending`, so an `already_done` story is sent back to planning with or without a workstream) | `POST /stories/{id}/edit` |
| Close an already-done story | an `already_done` story's rows lead in this order (`storyOperatorActions`): `close_by_person` (close with the verified reference; the CLI step fills `--ref` from `already_done.reference.value`), `abandon`, then `start_edit` | `POST /stories/{id}/close`: the commit the story's `already_done` record verified on its target branch is admitted on that record without another Git read (`verifyCloseCommit`), and any other reference is verified as every close's reference is; `POST /stories/{id}/edit` |
| Close a story | existing `abandon`; a story whose PR is open also needs `confirm_pr_close`, named by the detail read's `pr_close_confirmation` | `POST /stories/{id}/close` |
| Edit criteria, title, problem or non-goals | existing `update_criteria` (withheld while the story's content is locked; an implementing story is open until its workstream's first breakdown stamp and locked from then on; its refusal, `story.content_locked`, names `hashd replan <story> --from-commit <commit in progress>`, or the full replan when its workstream has none undone) | `POST /stories/{id}/update-criteria` or `/update-fields` |
| Take a suggested split | `split` (present for a stored split recommendation, including an Arc recommendation on an Arc child) | `POST /stories/{id}/split` |
| Answer a story bundle | `answer` on the story (admitted from `draft`, `pending`, and `approved` for a breakdown decision; `storyBundleAnswerStateRefusal`) | `POST /stories/{id}/answer` |
| Answer a workstream bundle | `answer` on the workstream | `POST /workstreams/{id}/answer` |
| Answer one pending question | `answer_clarification:<clarification ID>` on its story/workstream | `POST /clarifications/{id}/answer` |

The story question read uses `listPendingStoryQuestions` to combine the existing
story-scoped and own-workstream pending queries in question order. The story
question reads fill a withheld question's `presentation.answer_unavailable` from
its `answer_clarification:<id>` row, or from the story's `answer` row for a
question that belongs to the workstream, and clients render that field in place
of the reply control. A withheld story question's standing row carries the
refusal as its title and `question.answer_unavailable`, and the Web and the TUI
label such a row `Clarification cannot be answered now`. The story
bundle's `ListPendingStoryClarifications` query remains unchanged. `answerStory`
and the story's advertised `answer` row share `storyAnswerWorkstream` as their
scope decision: workstream-only questions delegate to `answerWorkstream` and
`workstreamAnswerAvailability`, while story-only questions keep their existing
owner and admission. Mixed scopes withhold the action and refuse submission
without saving or dispatching. Their Diagnostic gives the workstream command
first, and the story command afterwards only when the existing story admission
permits it; otherwise it explains the story's refusal. The mutation and story
availability share `storyBundleAnswerStateRefusal`. Clients use the served action
rows without duplicate routing logic. The Web story header intersects its
status-derived `CanEdit` and `CanAnswer` with the `start_edit` and `answer`
rows (`StoryDetail`, `web/internal/service/http_service_stories.go`), so a
pending story's AI edit and answer are offered exactly when those rows are
available. Question notifications use the shared
server presentation to offer `hashd answer show STORY-X --project=…`.

Clients look up the exact clarification ID; an absent row grants no offer.
Individual questions do not inherit the bundle's lifecycle restriction:
ordinary individual answers save text even where the bundle cannot resume
work. Arc rounds use `ResolveArcRound`, and only their completing answer
checks execution admission and an earlier Arc workflow. Arc-shaped split
decisions precede the ordinary story bundle's draft and workstream checks;
an approved story can also answer an ordinary split proposal. Judge CANT_TELL
bundles require the judge question to stand alone; the selected command's
guards are checked on submission. Merge-gate recovery answers use
`recoveryAnswerAdmission`, including the current failure, FIX binding,
allowance and answer-workflow liveness. Answer text and choice-specific
validation remain at submission. Availability reads save and dispatch nothing.

Executed answers addressed by clarification ID delegate to the existing entity
answer handlers (`answerStory`, `answerWorkstream`), retaining ownership,
execution admission, the workstream project lifecycle lock, and each operation's
transaction and post-commit publication. They do not use the ordinary individual
save-only path. The mappings are:

| Kind | Existing operation |
|---|---|
| Ordinary `breakdown_proposal` | `answerSplitProposal`: apply via `applyPlanSplitProposalTx`, reject, or dispatch a revised plan split. |
| Arc-shaped `breakdown_proposal` | `routeArcShapedSplitAnswer`: accept through the Arc request, reject, or revise; ordinary per-question blocks keep their existing semantics. |
| `breakdown_refused` | `answerBreakdownRefused`: proceed through breakdown preparation and run dispatch, or record hold. |
| `requirements_conflict` | `answerRequirementsConflict`: dispatch the amendment deriver with the resolved ruling. |
| `ac_edit_proposal` | `answerAcEditProposal`: dispatch apply, or close the proposal before resuming guidance-only. |
| Judge `CANT_TELL` | Existing `answerJudgeCantTell` and its individual-ID entry; selected command guards return their Diagnostic intact. |
| `merge_gate_recovery` | Existing recovery-answer admission and workflow dispatch; no agent executes in the answer request. |
| `plan_defect`, `ac_conflict`, `ruling_defect`, `ruling_conflict` | None: verdict-gate records are not answered. Both routes refuse a pending one with `verdictGateAnswerRefusal` (`answer.verdict_gate`), whose help names `hashd approve` and `hashd reject`; it resolves at the agent-stop gate. |

`decisionOptionAnswer` only normalizes selections for these decision handlers;
it is not an execution dispatcher. Unsupported selections receive an action
refusal Diagnostic with a command the operator can use, before any answer write.
Ordinary story bundles that mix a split decision with feedback, and workstream
bundles that mix breakdown or amendment decisions with other questions, are
refused before saving any part of the submission. Recovery questions outside
their admitted state or beside another executed decision cannot enter generic
feedback. Admitted recovery answers target only the recovery question, leaving
ordinary pending questions untouched.
Arc-shaped split bundles may combine their decision with ordinary labelled
answers, but cannot consume another executed kind as feedback. Individual split
decisions recheck their target ID and apply only to it. Workstream decisions
recheck their target under the lifecycle lock and retain the existing question-set
admission. The same read-only refusals govern `story_availability.go` and
`workstream_action_labels.go`; ordinary planning and Arc round answers retain
their own contracts.

FSM transitions are not uniformly reachable. `available_actions`
advertises a state's triggers with their guard results, and UI verb
gating reads that field -- but nothing asserts the inverse, that an
advertised trigger has a client that can dispatch it.

Triggers with **no client dispatch path** in
`server/internal/cli`, `server/internal/api`, `packages/hashd-tui` or
`packages/hashd-client`, split by whether anything else drives them:

**System-only (correct).** Emitted by a workflow, never by an operator:

| Trigger | Emitter |
|---|---|
| `all_commits_done` | runner cycle |
| `final_review_concerns` | final-review stage |
| `merge_gate_fix_verified` | the outer leg, once a merge-gate repair is verified (`RunnerRecordRepairReadiness`) |
| `merge_aborted`, `merge_aborted_to_pr_open`, `merge_aborted_to_pr_approved`, `merge_success`, `push_for_pr` | merge flow; the `merge_aborted*` edges also by dead-merge recovery (housekeeping, `hashd merge --abort`) |
| `resolve_failed` | ai-resolve |
| `rebase_conflict` | **the merge gate, and only the merge gate** (`runflow/mergegate_driver.go:325`) |

**Orphaned.** Declared in the FSM contract, dispatched by nothing
anywhere in the tree -- these transitions cannot currently fire:

| Trigger | Transition |
|---|---|
| `conflicts_resolved_and_merged` | `merge_conflicts` -> `merged` |
| `github_merged` | `pr_open`/`pr_approved` -> `merged` |
| `resolve_test_failed` | `resolving` -> `merge_test_failed` |
| `impl_complete` | `implementing` -> `active` (listed in `fsm/pipeline_forward.go` as forward progress, but never triggered) |

`available_actions` advertises orphaned triggers to clients as available,
because it reports the FSM's transitions and their guards; nothing
asserts that an advertised trigger has a dispatcher.

The `rebase_conflict` row is the one that produces deadlocks, and the
contract is narrower than "only the gate gets in". `rebase_conflict`
itself is emitted from one site, the merge gate: no publish path emits
it. `merge_conflicts` has one other entrance, and it is not that trigger
-- `MergeApprovedPRLocked` transitions there with an empty trigger when
its pre-merge rebase conflicts, which is an operator route (`hashd merge`
on an approved PR) rather than a hand-set state.

What that leaves is the publish verbs. A real conflict detected by
`pr push` or `pr create` leaves the workstream where it was, correctly
refused and with nowhere to go; merge-for-PR does transition, but to
`ready_to_merge` (`FailMerge`'s default), which is not a state where a
resolver is offered either. Those are the deadlocks.

### Adding a New Modality

When adding a new interface (web, WhatsApp, etc.):
1. Implement the [decision point matrix](../WF.md#decision-points)
2. Surface review context at every human gate
3. Default to direct merge; offer PR as opt-in action
4. Add a column to the [modality tables](../WF.md#modality-reference)

## Standing-record evidence and rendering

**Classing a new record.** An emitter sets `invalidated_by: code_change` in the
row's data when the reason is an answer about one specific commit -- a forge
verdict, a check run -- and leaves it unset when new commits cannot invalidate
the reason, such as a PR closed without merging. The fault choke
(`mergeflow.FailMerge` / `RecordMergeError`) reads the forge snapshot the leg
decided on rather than the wording of its reason: no snapshot, or one carrying
no verdict, is unset. A merge that stopped on a dirty main, an uncommitted
worktree, a missing worktree or an unreachable forge answered about the
repository, not about a commit, and is just as true after the next push.

**A failure started again.** A standing operation fault whose own operation
singleton has an open execution started strictly after the row is served
folded, on `current_notices` with `retried_at`, and counted nowhere a current
error is; the next read with no such execution serves it as an error again.
A failed or blocked run folds the same way under a live runner claim on a
newer run that started after it ended; a retained run failure under a
recovering operation does not.
The rule, the operations it reaches and how it is probed: WF.md
**Stopped-operation records** and **Publish liveness** above.

**Story-rebase outcomes.** The `story_rebase` operation results that stand,
as WF.md **Rebase** lists them. The landing is the one `succeeded` row
`api.CurrentErrorFromOperationResult` builds: its payload
(`mergeflow.StoryRebaseLanding`, written by `mergeflow.StoryRebaseLandingRecord`)
chooses its kind, its detail states the landing and its facts name each
generated file, and it still counts for the success sweep
(`latestSucceededOperationResultAt` and its SQL twin).

| Outcome | Stands | Error or notice | Replaced or retired by |
|---|---|---|---|
| Landing: `succeeded` carrying the landing's facts (`operation_landed`) | from the landing's acceptance, at the state the story returned to; where the rebase recorded a stop after that acceptance -- its reply lost, or a cancel -- the undo that finishes the landing records it again (`workflows.StoryRebaseRestateLanding`), declaring no second code change, so the landing stands over that stop | notice, stating the full base commit it landed onto, whether it was pushed, whether its carried uncommitted work was restored, every generated file that kept the base's copy, and the base-moved continuations before it | a newer `story_rebase` row other than a publication's confirmation; a newer declared code change (classed `invalidated_by: code_change`), never its own, recorded with it |
| Returned refused, failed or unresolved rebase: `failed`, with its refusal's own source where it has one | from the stop, recorded again by the return once the rebase is undone, so it stands at the state the story returned to | error, stating why it stopped, that the story is back at that state with its branch and uncommitted work as they were before the rebase, and `hashd rebase <story> -y` unless its own help names that; every help line, explanation, output tail and Diagnostic it recorded is kept | a newer `story_rebase` row; a newer `succeeded` row of any operation |
| Returned refused landing: `failed` | from the landing step's refusal, recorded again by the return | as the returned rebase | as the returned rebase |
| Returned unreached rebase: `failed`, with the first rebase step's own source | from a first rebase step proven not to have reached the rebase body -- its runner's workspace preparation reported incomplete, its server-side preparation failed, or its offer closed unstarted -- recorded by the return, which runs no undo, in its own transaction from the failure the workflow carries to it, reading no earlier row back | as the returned rebase, the step's Diagnostic kept whole, offering `hashd rebase <story> -y` and moving the story to another runner (`hashd story runner set <story> <runner>`) | as the returned rebase |
| Returned push refused for a reason other than the base moving: `failed` | from the push's refusal, recorded again by the return | as the returned rebase | as the returned rebase |
| Returned interruption: `failed`, "rebase was interrupted before completing" | from the workflow's ending, recorded again by the return | as the returned rebase, the interruption its explanation | as the returned rebase |
| Returned cancel: `cancelled` (`operation_cancelled`), "rebase was cancelled before completing" | from the person's cancel -- `hashd cancel <story>`, TUI `x`, Web "cancel rebase", one while the rebase waits on a conflict included, or a close that ends the rebase first -- at `rebasing` while the rebase is undone, then recorded again by the return, so it stands at the state the story returned to; a continuation rebase's cancel leaves the unlanded stop in its place | notice, stating that the rebase was cancelled, that the story is back at that state with its branch and uncommitted work as they were before the rebase, and `hashd rebase <story> -y` | a newer `story_rebase` row; never another operation's success, which sweeps faults only |
| Discarded on placement move: `discarded` (`operation_discarded`) | from a confirmed placement move to another runner that discarded a kept base-moved rebase resolution, written in the move's transaction and published after commit so it replaces the base-moved stop | notice, stating that the move discarded the resolved rebase and naming the full resolved commit and the runner it was on | a newer `story_rebase` row; never another operation's success, which sweeps faults only |
| Conflict waiting: `failed`, the conflict's record | while the rebase waits on a conflict for Go or AI resolve, the story at `rebasing` | error, naming the conflict and how to take it on | a newer `story_rebase` row, such as the next conflict's, the landing, or the stop that ends the rebase |
| Undo failed: `failed`, `rebase.undo.failed` | from an undo that failed on the runner, the story kept at `rebasing` | error, with `hashd cancel <story>`, which runs the undo again | a newer `story_rebase` row: the landing an undo finishes, or, once the story returns, the stop that ended the rebase, recorded again -- or, with none beneath it, a `returned` row, which reaches neither surface; a newer `succeeded` row of any operation |
| Landing not recorded: `failed`, `rebase.landing.unaccepted` | from a landing the server did not accept, the story kept at `rebasing` | error, with `hashd cancel <story>`, which finishes recording it | as the failed undo |
| Return refused: `failed`, `rebase.return.refused` | from an undone rebase whose return was refused, the story kept at `rebasing` | error, with `hashd cancel <story>`, which returns it | as the failed undo |
| Continuing: `continuing` (`operation_continuing`) | from a base-moved refusal of the landing's push, the 10th in a row at most, while hashd continues with a fresh rebase from the kept revision | notice | a newer `story_rebase` row, such as the continuation's landing, its stop or the publication's confirmation; a newer declared code change (classed `invalidated_by: code_change`), such as the continuation's own publication |
| Limit stop: `failed`, `rebase.push.base_moved_limit` | from the 11th base-moved refusal in a row, once the story has returned, with nothing continuing it | error | a newer `story_rebase` row, such as the "publication was confirmed" row once another operation's publication fulfills the series; a newer `succeeded` row of any operation |
| Unstarted stop: `failed`, `rebase.push.base_moved_unstarted` | from a continuation recorded and never confirmed started | error | as the limit stop |
| Unlanded stop: `failed`, `rebase.base_moved_unlanded` | from a continuation rebase that left rebasing without landing -- undone, cancelled or refused -- recorded by the leave in place of the rebase's own returned stop, whose reason it names, so it alone stands at the state the story returned to; a continuation whose first step never reached the rebase body carries that step's stop whole as a related failure, and its move to another runner as a next step | error | as the limit stop |
| Publication confirmed: `succeeded`, "The resolved branch's publication was confirmed", marked `publication_confirmed` | never: it is not an outcome of its own. It is recorded when another operation's publication -- a push, or parity that pushed nothing -- fulfills the series' refusals | neither; it still counts as a success for the sweep | not applicable. It replaces no landing, of its series or another; any other older `story_rebase` row it replaces as a newer row does, which is how a continuing notice retires when the publication declared no code change |

The confirmation (`mergeflow.CompleteLandingPublication`) carries no landing
and is never shown. A landing that publishes fulfills every outstanding refusal
in its own write without recording one under `story_rebase`, and no row it
writes beside the landing declares a code change, so none retires the landing
it stands beside. A landing that publishes nothing leaves its series' refusals
owed, and a later publication's confirmation follows it. Both
newest-per-operation readers, `api.latestOperationResultPerOperation` and its
SQL twin `ListLatestWorkstreamOperationResultsForProject`, pass over a row
marked `publication_confirmed` (`mergeflow.ConfirmsLandingPublication`) whose
next-older row of its operation is a landing, so the landing keeps the slot.
Neither matches the two by series: the landing's `resolved_landing` names its
own record and the confirmation's a refusal it fulfilled, and the confirmation
is no outcome of the rebase whichever series it fulfilled.

The return of an unlanded rebase is written in `StoryRebaseLeave`'s
transaction (`workflows.recordStoryRebaseReturn`, through
`RecordOperationResult`, published after the commit). It records the stop that
ended the rebase again: the newest failed, declined or cancelled
`story_rebase` row, passing over the records about the rebasing stage, which
the workflow tells by their typed source (`rebase.undo.failed`,
`rebase.landing.unaccepted`, `rebase.return.refused`), never by title. A
cancelled row is a person's cancel: the workflow's deferred ending tells it
from an interruption as `unfinishedAttempt` does (`temporal.IsCanceledError`)
and records it as the notice `mergeflow.StoryRebaseCancelledOutcome`, since
only a person cancels the workflow -- their cancel, or the close or removal
that ends the rebase first. The stop keeps its outcome, payload
and recorded Diagnostic; a row recorded flat is recorded again as the
Diagnostic of its title, detail, explanation, output tail, help and source,
since the continuing `failure.StoryRebaseConfirmed` step is typed. The return
is one of its facts. Where only records about the rebasing stage stand, the
return writes a `mergeflow.StoryRebaseReturnedOutcome` row instead, which
retires them and reaches neither surface; a landed leave retires its newest
stop the same way. A continuation rebase leaves through
`mergeflow.StopLandingContinuation` first: its unlanded stop, under
`story_rebase`, replaces the rebase's own stop as the newer row, and, under
`ai_resolve`, the rebase's own stop is retired by a `returned` row. Where it
records no stop, the rebase's own stands.

**What the reads serve.** Standing operation results separate a concise report
from its evidence. Composers retain full authored diagnostics in `explanation`
and actual subprocess output in `output_tail`, subject to existing capture
retention limits. Summarizing a report must not discard its diagnostic,
cleanup consequences, or recovery instructions.

**A judge that could not run.** When an implement-loop judge's agent call fails
(the test, build or review judge, or concern triage's oscillation judge: a
classified failure, an in-process kill at the stage's timeout, or a prelaunch
refusal), the run ends `failed` and
its `run_failed` record is the judge's failed stop, composed once by
`runflow.newJudgeFailure` from the stage's `agents.CallFailure`. Its `title` is
`The <judge> judge could not run: <reason>`, the reason being the call
failure's own. `failure_code` is the call's catalogue code: the result's
classification, or for a prelaunch refusal the refusal Diagnostic's code, else
`agent.prelaunch_refused`. A kill keeps its deadline descriptor's keys (the
bound, `setting`, `explanation`, `help`) and only the title is replaced; a
`usage_limit` failure keeps the account and agent from `agents.UsageLimitData`. The judge call's output and its
whole report are recorded as an `adjudicate_response` (`concern_triage_response`
for concern triage) transcript row and named
by `output_transcript_id`, which `GET /transcripts/{id}` serves; a row that
could not be written records `output_unrecorded` instead. The record's
`explanation` is that report bounded head and tail at 32KB, the implement
failure's bound, because the outcome crosses the activity boundary; a call
that failed with a Diagnostic carrying a body (a sign-in failure, a
`delivered_read_refused` refusal) records that body instead. That
Diagnostic's cause stays apart from the explanation: the record's Diagnostic
carries it, and the stage note gives it as `caused by:` after the explanation.
The payload names its judge under `judge` (`runflow.JudgeFailureFor`). For
the test, build and review judges, `runflow.NotifyRunOutcome` reads the run's
`judge_inputs` record before writing the row, on the usage-limit path too;
when the record is absent or incomplete it sets `judge_inputs_unrecorded`,
and `currentErrorFacts` renders the fact that the judge's inputs could not be
recorded, so Go runs the normal cycle. Concern-triage stops record nothing
and are never marked.
A plain Go and triggered run retries resume such a stop at its judge
through `dispatchWorkstreamRunWithTransitional`'s internal `resumeJudge`
opt-in, which sets `WorkstreamRunInput.ResumeJudgeFromRun` from
`judgeResumeFor`; both decide currency through `failedRunStillCurrent`, as
the `run` row's note does. A stop whose work was superseded is retired from
state the superseding write itself changes (`judgeStopSuperseded`): a
`command_generation` past the record's (reset, checkpoint reset, replan,
reject, the PR merged or closed on the forge), or a micro-commit no longer pending in the plan
with the recorded title and description (plan edits). The record itself is
kept.

Routine workstream, list, snapshot, and story reads serve bounded copies using
`mergeflow.MaxStopReasonChars`; membership and error/notice routing do not change.
Each row's `event_id` identifies its durable evidence. Explicit CLI details
(`--details`, `--details=N`, and workstream `--json`) retrieve that event without
reselecting historical faults; failed retrieval is disclosed. Event-log reads
retain the evidence; `hashd log -v` displays it, while the default listing does
not expand captures. Workstream `log --full` displays the transcript.

Terminal escapes are stripped server-side before summaries are formed and
operation results are published. Standing and event reads also sanitize legacy
records. Cause selection is best-effort; the retained diagnostic is authoritative.

The TUI workstream detail screen's default context panel
(`watch/detail_display.py`) prints every standing record the workstream detail
read (`GET /workstreams/{id}`) carries, apart from the families it states
through their own blocks (below), in every stage: `ready_to_merge`, `pr_open`
and `pr_approved` included. The faults, from `current_errors`, are why the
workstream stopped: they lead the panel's "Why this stopped" block
(`current_cause_lines`) in server order, ahead of the human-review park, the
baseline gate and the run row's blocked reason. The notices, from
`current_notices`, are not a stop -- the server's `stop` is projected from
`current_errors` alone -- and print after that block under their own `Notices`
heading, as the web card heads them (`standing_notice_lines`). A failed
provisioning's `provision_error` fault prints under "Why this stopped", beside
the other provisioning faults the server serves, followed by the `[G]` retry
and `[X]` close keys when their server actions are available; nothing replaces
the panel. No stage or runtime-status list adds or hides a record, so one the
server stops serving leaves the panel on the next refresh; the one exception
is the in-flight rule below, which holds back a merge or
resolve record over its own operation's stage. The run row's blocked reason and
upstream summary read the run row, not those lists, and stay off in the
merge-track states. Each record prints once, and whole: the headline carries
the title's whole first line, any further title lines print beneath it, and
the panel adds no line, entry or length bound to the title, detail,
explanation, captured output or recorded next steps; the panel scrolls. (What
the read carries for an operation row is already the server's bounded copy,
`boundedStandingRows`.) Each record's fields appear in the web standing-outcome
card's order: the heading and title, the detail, the explanation when it
differs from the detail, the facts, the cause, the captured output, then the
recorded next steps. A record's
headline names the operation and the outcome the row carries: the heading
supplies whichever of the two the record's own title has not already said, and
a title that says both -- "add-commit declined by the planner" -- is the
headline on its own, styled by the surface the row arrived on. Two records are
the exceptions and keep a pinned heading whatever their title: the merge
record's `Merge stopped:`, so it reads the same on the panel and in the status
box, and the run's failure record's `Run failed:`, the web's label. The merge
evidence -- the forge snapshot, the changes-requested freshness note, the failed
review read -- stays gated to rows naming the merge operation, because those keys name
answers a merge leg read from the forge; captured output is ungated, matching
`hashd show --details`.

A record that names no operation is headed by its kind in the web's words
(`Run failed`, `Stage timed out`, `Automation waiting`): `RECORD_KIND_HEADINGS`
is a copy of the web's `standingKindLabels`, pinned by a drift test. As with
operations, the heading supplies only what the title has not already said,
apart from the pinned `Run failed` heading. A kind neither names is headed as
the web heads it, by its source tag's last segment.
Three current-error families have blocks of their own on that screen and are
the only kinds the panel's records leave out (`DEDICATED_RENDERER_KINDS`): the
latest review's blocking findings, the blocking clarifications and the baseline
failures. Those blocks summarize rather than print the row whole -- the status
box's clarification block bounds its questions and options, and the baseline
gate names the read of a list it bounds -- and that existing bounding is open
for operator direction. The park's own `run_blocked` row prints in the park
block, without the title the stop line states, rather than among the faults.
That row is written once by the server (`runflow.ReviewParkRecord`, through
`ParkForHumanReview`): the park's reason, the micro-commit it stopped on with
its plan title, the stage review's verdict and confidence against the commit
threshold, and the approve step naming what it commits and continues with --
no client composes or rewords it, so the park block's record is the whole
explanation on every surface.
Every other record of the current run -- its failure, an event-derived stage
failure or timeout, a blocked run row -- is one copy: the run row's blocked
reason prints only when no such record prints that text, and the run-history
block names the failed stage without repeating the text those records print
-- a title, a detail or explanation, a step. Whatever the records do not carry
stays in the run-history block: a bare record ("failed at <stage>" and nothing
behind it) leaves the stage's own reason and steps as their only copy, and a
stage note is left out only when the whole note is text a record prints --
otherwise it prints verbatim, repeated wording included. When one of them is
the server's upstream-overload record, it is the panel's statement of the
incident, and the panel's own `Upstream incident` summary under "Why this
stopped" is left out; with no such record for the run, the summary stays. The
client selects the records once, in the selector both surfaces read
(`standing_records`), on the row's kind. The always-on-screen status box beside
that panel prints none of these records: it states the workstream's position,
and the one record text it carries is the
merge record's headline, cut to one row, as the stop reason of the merge
terminal-acknowledgment banner. On the panel, only the merge record gets a
state-appropriate default when its leg recorded no steps, asked of the screen's
guard-aware action rows so a verb the server would refuse is not offered; no
default is invented for any other operation.

Rendered is not the same as standing. A record whose own operation is running
again right now is held back until it is re-recorded, because it is the last
attempt's answer to a question being asked again: the merge record while the
workstream sits at `merging` or `resolving`, while the merge substage ladder is
live, and once a merge has landed and the read that sweeps the record has not
arrived yet; the `ai_resolve` record while the workstream sits at `resolving`.
The paint that acknowledges a merge terminal state runs before the read
carrying that attempt's own record and holds the merge record back for the same
reason -- that one alone, not the records beside it. Every other standing
record renders in every state, `active` included.

## Commit and merge rejection evidence

#### Commit rejection carryover (a refusal the next run is told about)

A refused commit -- a pre-commit hook, an `index.lock` collision that
outlasted the retry budget, a failed index read, workflow-owned artifacts
staged -- leaves the implementer's work sitting in the worktree. The stage
records `work_uncommitted` and the run fails on `commit` -- unless the refusal selects the automatic repair described under Recognized lint refusals.

- **One evidence record.** The whole capture (both streams, kept as captured
  without URL-userinfo or Authorization-header pattern scrubbing) is
  written once, to the `commit_output` transcript row for that run.
  URL admission and transcript protection are separate, and the capture
  depends on the second, not the first. Admission
  (`gitnet.RefuseCredentialedURLs`) checks only the inputs hashd itself is
  handed -- config values, clone and remote URLs -- and never inspects
  command output. A credential hashd injects stays out of the capture
  structurally (git's Authorization header rides the child's environment or
  a loopback forwarder, never a URL or the command line), and project-env
  secret values are scrubbed from command output by exact value
  (`commandexec.Run`, or for a retained console log the log's finish, which
  scrubs the command's raw private output file into the published log once
  the command has ended). Merged-stream paths -- a retained console log
  (`OutputFile`) and `ScrubbedOutput` -- scrub the combined stream, so a
  value split between stdout and stderr is caught; a non-retained in-memory
  capture scrubs stdout and stderr independently, so such a split value is
  not. An agent's output is never scrubbed. A credential a
  hook or the command prints itself -- an `Authorization` header it echoes --
  is outside those protections and is captured as printed.
  The activity result and run failure payload carry
  `output_transcript_id`; the stage note and the events carry git's report
  bounded at its own capture point (the last 32KB) and link to that record
  for the remainder rather than copying it whole. The operator's next
  steps name both routes -- the `GET` reference an agent can follow, and
  `hashd --project <project> log <ws> --transcript`, which renders the
  workstream's *latest* run. A write that does not land says so (`output_unrecorded`) rather
  than leaving the absence to read as "nothing was captured". A refusal the lint recognizer accepts also carries `lint_recognition`, described under Recognized lint refusals below.
- **The merge failure route keeps one too.** Every failure through the
  shared merge chokes (`mergeflow.FailMerge`, `mergeflow.RecordMergeError`)
  and the post-rebase test failure (`mergeflow.FailPostRebaseTest`)
  writes its capture whole, once, to a `merge_output` transcript row
  (`mergeflow/evidence.go`) linked to the workstream and to the story when
  the leg holds one. So does the PR-mode pre-merge-conflict leg, which
  records its own blocked stop instead of passing through a choke: one
  conflict must not keep its output on the local path and drop it on the
  PR path. The chokes' rows carry no run id -- those legs run
  outside any run -- so an operator reaches them by id, through
  `GET /transcripts/{id}`. The post-rebase leg is the one that holds a run:
  it writes the synthetic merge run row that the capture failed, links its
  evidence row to it, and its route is the run-pinned
  `GET /workstreams/{ws}/run-transcript?run_id=...` form. A run id is never
  invented to reach that route. The durable records beside it name that one
  record with `output_transcript_id` and keep only their bounded excerpt of
  the capture: `output_tail` on the `system_error` payload and on the merge
  stop row -- the last 8000 runes off the chokes, the last 30 lines off the
  post-rebase leg, themselves capped at those same 8000 runes by the row
  writer -- because a rejected push or a pre-push build prints its cause at
  the bottom. The post-rebase run row is the exception that keeps its own
  whole copy beside the record: `hashd show` and the FIX handoff
  read `output` off it when `output_tail` is empty. The `merge_failed`
  frame's own bounds are unchanged. A write that does not land records
  `output_unrecorded` on the records and no reference, and the failure it
  was reporting still lands in full -- the records, the frame and the park.
  **The read that reaches it.** Every record that names the evidence by id
  also carries, in its `help`, the read that serves that record whole: `GET
  /transcripts/{id}?project=...` off the chokes, the run-pinned
  run-transcript form off the post-rebase leg. From a workstream id that is
  the merge stop on `current_errors` (the chokes), and the `system_error`
  row on the workstream's events read, whose steps come back through the
  diagnostic `GET /events/{id}` serves -- the post-rebase leg writes no
  stop, so that row is its whole durable account and the only place its
  route is. No new endpoint and no command: the always-on reads serve a
  bounded cause, and this is where the rest of the output is. When the
  evidence write did not land, the step says there is no record to read
  instead of naming one an operator would follow to a 404. Recorded help is
  advice, not permission -- `available_actions` still decides what may be
  done to the workstream.
- **Carryover.** The next run that selects the SAME micro-commit gets the
  newest unresolved rejection in its implement prompt as a
  `COMMIT-REJECTED` entry -- untagged, because it is work to resolve now
  and not `[FIX]` history. This is not gated on the FIX cycle: an ordinary
  retry is exactly the attempt that needs it. It is not gated on the fresh
  prompt either -- a retry that resumes the agent's session (operator
  feedback, a crash resume) carries the same entry, because the session
  ended before git refused and cannot know the reason otherwise. The entry
  carries git's whole report: both paths resolve the transcript ID into the
  stored capture, and a record that is gone, damaged or mismatched fails
  the attempt rather than launching an implementer that cannot see why git
  refused -- naming the reset and skip that clear the rejection, since
  every later run reads the same record. A read that merely faulted is
  infrastructure and rides the activity's retry budget instead. Legacy
  inline output and prose references remain readable. Entries scoped to
  another micro-commit are never carried, and a rejection whose plan entry
  is marked done (`hashd skip`, a landed commit) or gone is declined before
  any run row is read. A refusal that selected the automatic repair is delivered the same way while its run is still going, and stays deliverable to every later attempt on that micro-commit until retired.
- **A stage kill is not a refusal.** A commit stage killed at its deadline
  before any leg reached a verdict records `deadline_unjudged`: the work is
  still uncommitted, but the row names nothing an implementer can resolve
  and a bare retry is the whole cure. The carryover skips such a row rather
  than deciding on it, so a rejection the kill interrupted stays ahead of
  the next attempt.
- **Refusals the implementer cannot clear** carry an `operator_action`
  sentence under its own key. `implement_fix_requirements_section.md` keys
  its stop on that entry: the implementer verifies whether the obstruction
  still stands, and reports `blocked` rather than removing a lock, editing
  a workflow-owned file, or bypassing a hook.
- **Retirement.** A `context_superseded_at` stamp on the run row says the
  failure is answered; the original outcome and its evidence are never
  rewritten. The commit landing retires that micro-commit's rows (the
  crash-recovery leg included). `hashd reset`, `hashd replan` and the
  partial-breakdown splice retire every one the workstream carries,
  because each regenerates micro-commit ids from the same sequence -- an
  id that reappears names different work. Retirement also renews the micro-commit's automatic repair; `hashd reject --reset` retires nothing and renews nothing.

#### Recognized lint refusals (golangci-lint)

`server/internal/runflow/commitlint.go` recognizes one kind of commit refusal: a capture whose only failure is findings from any linter in a complete golangci-lint v2 text report. It is a deterministic parser, not a model call, registry or setting, and it fails closed: every line of the capture must be accounted for, or the refusal is unrecognized and keeps the existing manual path. Its benign wrapper-line list lives in the same file; its fixtures, each with recorded provenance, live in `tests/fixtures/commit_lint/`.

- **Supported.** The golangci-lint v2 text report closed by its issue summary (`<N> issues:`, then `* <linter>: <count>` per linter), with findings `<path>:<line>:<col>: <message> (<linter>)`, whose per-linter counts must match the summary. A finding may carry its source line and caret line directly under it. Several reports in one capture are each checked on their own.
- **Not supported.** Summary-less reports and every other golangci-lint output format; arbitrary hook scripts.
- **The benign list.** Each entry is an exact line shape with variable parts only at fixed positions. Shell errors a hook prints (for example `hooks/pre-commit: line 90: printf: Broken pipe`) are never benign wrapper lines, and no entry matches on a hook's path or line number.
- **The decision.** It is made once, in the commit stage, after the capture is written to its `commit_output` row and read back, and only for a refused `git commit` that created no commit and carries no `operator_action`. It is stored as `lint_recognition` in `stages.commit.details.data` with every finding; operator text and any later routing read that record, never the capture. A finding list that does not fit the 32KB delivery budget is stored as unrecognized with reason `findings_exceed_delivery_limit`, and the refusal takes the manual path.
- **What the operator sees.** A recognized decision replaces the generic `git commit failed` record: title `Commit blocked by Go lint`, an explanation listing every finding in report order, and a retry step saying the implementer repairs the refusal in the same unfinished micro-commit, followed by the same reset and skip alternatives and evidence routes. That text is derived from the decision alone; no capture line, including the hook's `--no-verify` advice, becomes a next step. Clients render the stored title, explanation and help unchanged. An unrecognized or absent decision keeps the generic record.
- **Automatic repair.** An eligible recognized refusal spends the micro-commit's one automatic repair (recorded on the run row, retired with its rejection context) and records a `loop_triggered` event with trigger `commit_refused` before the same run re-enters implement through `commit_refused_repair`; the repaired diff passes test, review and the human-gate decision again before it can commit. Once it is spent, a later refusal of that micro-commit the implementer could act on -- recognized or not, in that run or a new one -- fails on `commit` with its own title and help, `automatic_repair_used: true` in its details data, and an explanation closing on the sentence that the repair was already used. An `index.lock` that outlasted its retry budget, an unreadable index and an unjudged kill are not refusals and record nothing new; an allowance that could not be read says so on the record.

Adding a format or tool:

1. Obtain a complete, provenance-labelled report from the real tool.
2. Define how the report's completion is established and how every line of output is accounted for.
3. Add positive fixtures plus truncated, mixed and tool-error negative fixtures.
4. Exercise the real hook-to-capture-to-handoff integration.
5. Keep the single stored decision and the one-repair allowance.

Adding a tool must not add another recovery loop or a client-side parser.
