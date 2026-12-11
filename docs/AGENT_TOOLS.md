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
