# Keep agent tools current

Each runner reports the agent tools it would run: their versions, whether a
newer release exists, and which installer owns each one. hashd does not install or update
them; this page says where to read the report and how to act on it.

## 1. See what each runner reports

Any of these shows a runner's agent-tool facts:

- `hashd runner show <runner>`, under `agent tools:` in its setup report.
- **Fleet** in `hashd watch` (the command palette's `fleet` command), under
  **Agent tools** for each machine.
- The **Fleet** page of the web UI, under **Agent tools** for each machine.

`hashd doctor` lists the setup checks of every runner you can see, and says
when a runner has reported nothing or its report is stale; read the tool facts
themselves with `hashd runner show`.

Each fact names the agent and gives:

- the version hashd would run, or missing;
- whether a newer release exists, or unknown with the reason;
- the installer that owns the binary, or why hashd will not act on it (pinned,
  not writable by the runner's user, or installer unknown) with the reason.

A missing tool is listed only when a project the runner takes names that agent
for a stage; present tools are always listed. No report means unknown. A
disconnected or revoked runner's report is labelled stale (`hashd runner show`
says `stale; runner disconnected or revoked`; Fleet says "Historical report;
last successful check-in"); reconnection reports the current state.

What each fact is measured from, and which agents report one:
[Runner setup observations](REMOTE.md#runner-setup-observations).

## 2. Know when the facts refresh

A runner observes its agent tools when it connects and again when it
reconnects. While connected, it observes them again on its own after
`timeouts.runnerconnect.agent_tools_interval` (6 hours shipped; 0 observes
only at connect), and sends the whole report on its next heartbeat check-in.

`hashd doctor` and `hashd runner show` ask each connected runner they
report to observe its setup at once, so after you fix a machine they show
what it reports now. A runner that has not answered after
`timeouts.api.runner_head_observation` (10 seconds shipped), because its
agents' version and newest-release commands take longer, is shown with its
last report; its observation still arrives through its check-in, and the
next read shows it. A disconnected or revoked runner is not asked and shows
its last report.

## 3. Update a tool hashd will not act on

For a tool hashd will not act on (pinned, not writable by the runner's user,
or installer unknown), the report shows the command to run on that machine:
`run on <machine>: <command>` in `hashd runner show`, and
**Run on <machine>:** in Fleet. The command comes from the agent's own
declaration: the owning installer's `update` when that installer has the tool
pinned or cannot write it, otherwise the agent's `install`.

1. On that runner machine, as the runner user, run the command shown.
2. Run `hashd runner show <runner>` or `hashd doctor`: each asks the
   connected runner to observe at once and shows the refreshed facts
   (step 2). Fleet shows them once that observation has arrived.

The runner service runs with the `PATH` of the shell that installed it. If the
command puts the tool in a directory that `PATH` does not include, run
`hashd runner service install` again from a shell where the tool is found
([Run the runner in the background](BACKGROUND.md#run-the-runner-in-the-background)).

How hashd decides the newer release and the owning installer, and how an agent
declares them:
[Tool release declarations](AGENT_MANAGEMENT.md#tool-release-declarations).

## 4. Be notified of a newer release

While `upgrade.auto_harnesses` is off (step 5), every active owner and admin
of a team server, or the solo user, gets one standing notice per agent and
exact newer release, whatever the number of runners or projects: for example
`Claude Code 1.2.0 is available`. It is a system alert: it shows as a toast,
in the Notification Center, on Telegram and Slack where those are linked, and
it stays until it is dismissed or resolved. hashd reads it again from the
runners' stored reports, with no runner needing to connect: after every setup
report a runner sends (step 2), when the server starts, at once when
`upgrade.auto_harnesses` is set to `false` or reset, and when someone is
promoted to admin or an invited admin first signs in.

A release is known once any runner's report names it as the newest
published one. The notice lists every runner whose installed version is older
than that release, whichever release its own report named, the server's local
runner and disconnected runners included, each with:

- the runner, its machine and the installed version;
- when it was observed, and whether the connected runner confirmed it or it
  is the last report of a runner that is not connected now;
- `Update: hashd runner tool update <runner> <agent>` when hashd can update
  it now, or why it will not (runner offline, installer pinned, not writable
  or unknown) with the steps to take;
- the command to run by hand on that machine, from the agent's declaration
  (step 3).

A runner whose installed version cannot be compared with the release (and
whose own reading does not settle it), or whose report observed no agent
tools, is listed under **Inconclusive readings**: it neither confirms nor rules
out the release, so it keeps the notice standing but never raises one.
A missing tool is no installation.

- **Delivery.** Each person is sent a notice once. Later reports rewrite its
  text in place, with no new toast or message and no higher count. Another
  release of the same agent is a notice of its own.
- **Dismissal.** Dismissing it, one row or all, hides it for you; later
  reports do not bring it back while hashd keeps the dismissed row.
- **Resolution.** It ends, as cleared, only when no runner's report shows an
  installation older than that release or an inconclusive one: each updated
  to it or later, removed, or its runner removed. A runner going offline, a
  stale report, an inconclusive reading or your dismissal does not end it.
- **Access.** Only a current owner or admin is sent it, reads it, active or
  in its history, or dismisses it; someone demoted loses it at once, and
  someone promoted is sent a standing notice at once.
  The notice grants no maintenance rights: each command checks its own.

These guarantees hold only as long as the records behind them exist, and
two different records can be lost:

- **Lost evidence.** Each setup report replaces the runner's last one whole,
  so a report that can no longer read the newest release drops the earlier
  reading. Once no stored report names the release and no notice of it
  stands, hashd cannot notify about it until a fresh report reads it again.
- **Lost notification history.** Alert rows a person dismissed are pruned
  after the 90-day alert retention. A missing row counts the same as never
  notified, so the next reconcile (any of the moments above, a server
  restart included) notifies that person again, from the reports still
  stored, about a release they still show outstanding.

The same release therefore notifies a person again only in two cases: the
notice was resolved, which ends its condition (the resolved row stays in
history but no longer holds it back), and the release is outstanding again;
or their dismissed row was pruned. While a person's active or dismissed row is
kept, restarts, consent changes, role changes and reconnects neither deliver
it again nor reopen a dismissal. A notice written just before consent is
given is not sent to the desktop, Slack or Telegram while consent stands; it
stays in the Notification Center.

## 5. Consent to automatic harness maintenance

The system-only `upgrade.auto_harnesses` setting records whether this server
consents to hashd updating agent tools on runners by itself. It is off by
default, on new and existing servers alike: unset and reset both leave it
off, and an explicit value is kept across reads, restarts and upgrades.

```bash
hashd config get upgrade.auto_harnesses
hashd config list                        # includes upgrade.auto_harnesses
hashd config set upgrade.auto_harnesses true
hashd config set upgrade.auto_harnesses false
hashd config reset upgrade.auto_harnesses  # back to the default, off
```

The value is `true` or `false`; any other value is refused, and so is a
project-scope write (`hashd project config set`): one server-wide answer
applies to every runner. As for every system setting, only the solo user, or
an active owner or admin on a team server, may set or reset it.

The setting is consent only. It is independent of hashd's own runner and
CLI/TUI matching, which follows the separate `upgrade.auto_match` setting:
that one is on by default and reset turns it back on, while reset turns
`upgrade.auto_harnesses` off ([Install](INSTALL.md)). Neither setting upgrades
the server: the server itself is upgraded only by its operator; no client or
runner upgrades it. Changing either leaves
the other as it was. `upgrade.auto_harnesses` changes neither what runners report (steps 1 and
2) nor the manual updates above (step 3). While it is on, the release
notices of step 4 are neither raised nor updated, and the ones standing are
not resolved by it, nor is anyone's notification history erased. Setting it
back to `false`, or resetting it, reconciles the notices at once from the
stored reports, and withdraws consent from every later automatic update.
In both settings runners keep reporting on connection,
periodically and on request (steps 1 and 2), and an owner or admin can still
update by hand (step 3). Automatic execution, its waiting
periods and retries belong to STORY-1283.
