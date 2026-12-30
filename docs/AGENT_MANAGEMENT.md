# Agent Management

## Agent-driven Project Add

For scripted onboarding, agents should treat `hashd project add` as a two-step flow:

```bash
hashd project add /path/to/repo --no-interview --suggest
hashd project add /path/to/repo --no-interview
```

The first command runs investigation only. It prints the canonical settings block, stores those proposed settings in the project-add cache, and exits without modifying project state. If no agent produced a value (every investigation task failed, or none could start because no agent is signed in), it stores nothing, leaves any earlier stored defaults as they were, and exits non-zero with a Diagnostic naming the next step.

The second command reuses the stored defaults, applies any explicit flag overrides, prints the same canonical settings block again, and then executes project add. The new project's `config.yaml` holds only what was chosen for it; every other setting comes from the system config or the defaults.

Use explicit flags on the second command when the proposal needs correction, for example:

```bash
hashd project add /path/to/repo --no-interview \
  --description "Payments API" \
  --git-name "Alice" \
  --git-email "alice@example.com"
```

Interactive operators can still use:

```bash
hashd project add /path/to/repo --suggest
```

That runs the same investigation, stores the defaults, and then opens the wizard with AI-prefilled values.

A repository whose investigation fails or times out keeps its commands as detected from the repository, and the failure is shown as a warning naming `hashd project interview --suggest`.

When the agent answers that a repository needs no build command, the add keeps a build command the repository declares, such as a Makefile target or package script, and shows a warning. A build command the scan only guessed by convention, such as a bare `make`, is dropped and the build is skipped.

Before the investigation starts, the server checks that you are signed in for each of its agents (the `detect` agent for commands, the `pm_describe` agent for the description and tech stack) where it would run, without launching one. `project add --suggest` starts no task whose agent you are not signed in for. It shows that agent's refusal and sign-in command once, however many tasks the agent runs, and keeps the repository's values for those tasks. `project interview --suggest` does the same for the `detect` agent and keeps the project's saved commands. When the runner's stored login record cannot settle the question, the investigation starts and the run's own check decides.

While the investigation runs, `project add --suggest` shows a line for each description and tech stack task (for a multi-repo project, one per non-ignored repository, then the synthesis as the description, then tech), and a commands line for each primary or active repository whose investigation started (named `commands <repo>` in a multi-repo project). The commands tasks run alongside the description, so a commands answer or failure is shown and applied as it arrives. Each line shows its agent, whether it is waiting, running, done or failed, its elapsed time from its own start against its own limit (`stages.pm_describe.timeout` for the description and tech stack, `stages.detect.timeout` for commands), and the last file its agent read, or a failed task's one-line reason: a refused, timed-out or failed agent. The step ends when every line is done or failed, and the wait for a commands answer never ends before its limit has passed since its start. On a terminal the lines redraw in place, `--yes` included; otherwise each start, file read, end and failure is printed as a plain line. A failure's full report is still shown whole in the warnings.

When the commands investigation rejects the detected build command, it proposes the build command the repository itself names (a Makefile or Taskfile target, a package script or a CI step). It proposes no build only when the repository names none, and its justification says so.

Each command the agent proposes is tried as its answer arrives, before the
proposal is shown, printed or stored: `bash -lc` in the repository's checkout,
where exit 126 or 127 means the command cannot be launched. A command that
cannot be launched is not shown; the add asks that repository's detect agent
once more, with the command's exit code and whole output, and tries its new
answer the same way, while the commands that launched stay as proposed. When
the first answer left lint inside a replaced command and the second answer puts
it inside a command that launched or that a flag, a stored value or a skip
keeps, the first answer's failed command stays and goes to you. A
second answer with no command for the failed one counts as one that cannot be
launched, except a build it withdraws as skipped, which leaves no build
command. You
then review the tried proposal in the usual wizard. If a command from the
second answer cannot be launched either, an interactive add shows you the
command and its whole output and asks for your own; without a terminal, or
with `--yes` or `--no-interview`, the add is refused, naming the command, its
output and the flag that supplies it. After the review the usual launch check
runs, except that a command already tried and not changed since is not run
again. A command you type, edit or pass by flag gets that check and its
refusal, which shows each such command's whole output under `Output:`, and is
never sent back to the agent. Both refusals name each missing program once
(a command's leading program that `command -v` cannot find in that same
`bash -lc` shell), with every repository, key and command that needs it. With `--no-dry-run`, or for a
repository the server took in, nothing is tried. The check asks only whether a command can be started
here: one still running at its 10-second limit, or one that exits with any status, is accepted with no
warning.

## Switching Agents

### See what's installed

```bash
hashd agents
```

Shows every declared agent: whether each binary is installed, where it was found, and the health of any credential registered with the server. It does not list stages -- `hashd project config get stage_agents` shows the effective per-stage assignments.

Owners and administrators can disable an agent server-wide with
`hashd config set agents.<name>.enabled false`, and re-enable it with `true`.
Every declared agent is enabled by default, including in solo mode. Project
settings cannot override this property. `hashd agents` reports disabled agents
and Fleet marks them, with sign-out but no sign-in;
`hashd agents --suggest` considers only agents the server enables. Assignments
are preserved and running stages continue. Selecting a disabled agent, resetting
to a disabled inherited assignment, or starting the next stage on it is refused
with the setting to change. The same decision applies to local and remote runners.


hashd installs or updates an agent binary only on request: `hashd runner tool update <runner> <agent>`, `hashd runner tool update --all` and `hashd runner tool install <runner> <agent>`, offered to the runner's owner or an administrator. Each runs on the runner as its user, without sudo: the proven installer's declared `update`, or hashd's own install into the tools directory (`hashd_install`). An update installs exactly the release the runner's observation checked when it offered the update (`latest_version`), never a newest release read again later; the runner refuses it before any installer runs when that release is not an exact `major.minor.patch` or is no longer newer than the version installed then, and the next observation offers the update again if one is due. An explicit install of a missing tool has no installed version to compare and takes the declaration's newest release. Before the operation releases the runner's stages, the runner probes the agent once, as a stage launch finds it: an update succeeds only when the lookup finds the binary it updated and that binary reads exactly the checked release, and an install only when the lookup finds the copy in hashd's tools directory with a readable version. Otherwise the operation fails with a Diagnostic naming the expected and the observed binary or release and the next step: put the intended binary first on the runner's PATH and restart the runner, or run the shown command as the runner's user and retry. hashd does not search for another copy, retry or reinstall. hashd never pins a version or downgrades, and a dispatch whose agent is missing is refused with the install command.

### Per-stage assignment

Each workflow stage has a "shape" describing the invocation it needs. Assign an
agent that supports that shape; `*_resume` stages inherit their base stage's agent.
`hashd project config get stage_agents` (or `show stage_agents`) lists the agent each stage launches and the entry that chose it; `config list` shows only the raw entries, which role entries make an incomplete answer.

```bash
# Assign qwen to the breakdown stage
hashd project config set stage.breakdown qwen

# Assign claude to review
hashd project config set stage.review claude
```

Resume stages are not separately configurable. A `*_resume` stage continues a session its base stage opened, and that session id is specific to the agent that minted it, so `review_resume` always runs on whatever `review` runs on. It has no agent key of its own at any layer: the agent comes from the base stage's ladder alone, role entries included -- project `stage_agents.review` > project `stage_agents.reviewer` > system `stage_agents.review` > system `stage_agents.reviewer` > the stage's `default_agent`. `adjudicate` and `scope_adjudicate` add two rungs before their default, project then system `stage_agents.reviewer`, so they fall back to the reviewers' agent when nothing names theirs. A matched entry whose agent is not declared in the registry or has no shape for the stage keeps the stage on that agent rather than falling to a lower rung or its default, and its launch is refused with a Diagnostic naming the stage, the agent, the setting key and layer (and either the valid agents or the missing shape), so no other agent runs in its place. Assigning a base stage therefore carries its resume with it, and a write to a resume stage's agent key is refused.

A stage runs the agent of the first `stage_agents` entry that matches, where
`<stage>` is the stage (its base stage for a resume stage) and `<role>` is that
stage's role:

1. project `stage_agents.<stage>`
2. project `stage_agents.<role>`
3. system `stage_agents.<stage>`
4. system `stage_agents.<role>`
5. project `stage_agents.reviewer`, for `adjudicate` and `scope_adjudicate` only
6. system `stage_agents.reviewer`, for `adjudicate` and `scope_adjudicate` only

Then the stage's own `default_agent`. An `adjudicate` or `scope_adjudicate` entry, or a `reviewer_adjudicator` entry, in either layer outranks a `reviewer` entry in both. A key present with any value matches, and a project `stage_agents` that is not a map hides the whole system section.

A `stage_agents.<x>_resume` entry left in an existing config file loads without error and is ignored: nothing rewrites the file, and there is no migration for it. Reset still accepts those keys on purpose, so clear a leftover with `hashd project config reset stage_agents.<x>_resume`, or `hashd config reset stage_agents.<x>_resume` for a system-level one. The refusal a write returns names that same command.

Validation prevents incompatible assignments: an agent must support the shape of every stage it is assigned, including the resume shape its base stage implies.

### The web Settings > Agents panel

Settings > Agents has **Agent properties** and **Stages**. Agent properties shows one Enabled/Disabled toggle per declared agent; owners and administrators can change it. The TUI offers the same properties and opens the existing stage configuration editor from Stages. Disabled assignments remain visible, with the setting to change before the next stage.

The Web Stages section keeps the grid with one table per role. The default groups are `planner`, `coder`, `reviewer` and `reviewer_adjudicator`, in that order; any other role the server reports gets a table after them, and stages no role covers are listed last in a table with no role row. Each role table opens with the role's own row, then lists the stages the server places in that role (the `stage_role` field of `GET /projects/{name}/stage-agents`). Every row has agent, model and effort cells. Rendering the panel writes nothing; each cell is edited in place.

A scope control above the grid chooses where writes go: **this project** (the project layer) or **every project on this server** (the system layer, which every project inherits unless it sets its own entry). The grid always shows this project's effective table. The chosen scope decides which layer every cell's set and reset writes, which layer's entry decides whether a cell offers a reset, and the layer the roster card's "Use for every stage" writes. Where the entry in force for a cell is not the chosen scope's own entry for it (the key or layer `/stage-agents` reports differs, or for a role cell the layer holding the entry differs), the cell names the winning entry by its key and layer, for example "in force: stage_agents.implement · project" at system scope: a system write does not change what that project runs while the project entry stands.

The server owns authorization. A system-scope write goes to `PUT /config`, `POST /config/reset` or `PUT /config/stages-use` with your credentials, the same endpoints `hashd config set`, `hashd config reset` and `hashd config stages-use` use, and the server allows it only for a central config administrator (`requireCentralConfigAdministrator`). The panel adds no check of its own and offers the system scope to everyone; a refused system write, for example by a non-administrator in team mode, shows its Diagnostic at the cell like any other refusal.

A stage cell shows the effective value and what supplied it, exactly as the server reports them: the stage's own entry, a role entry (naming the role), the reviewer fallback, `stages.<stage>.model`, or the default. A value from project or system configuration is followed by the config layer (`project` or `system`) that holds it; a value supplied by the default has `default` provenance and no config layer. A cell the server flags `not_applicable` reads "not applicable", because the launched command has no slot for that value and it is not sent to the agent. A `*_resume` row names the base stage it follows and shows its own row's values.

A role row shows the `stage_agents.<role>`, `stage_models.<role>` and `stage_effort.<role>` entries and the layer that holds each one: the project's entry if it has one, otherwise the system layer's. A role with no entry reads "none set". `reviewer_adjudicator` with no agent entry reads "follows reviewer".

Each role cell and each stage cell (except on a `*_resume` row) edits one entry at the chosen scope's layer: `stage_agents.<key>`, `stage_models.<key>` or `stage_effort.<key>`, where the key is the stage or role. The agent cell is a select of every agent `GET /agents` lists, in three labelled groups: **verified** (installed, registry status `active`), **not verified** (installed, status `available`) and **not installed** (whatever the status), which are listed but cannot be chosen. A stored entry naming an agent that is not installed still shows as the cell's value. Saving an agent that is not verified first opens a confirmation dialog; **save anyway** sends the write with `force`, the same flag `--force` sets on the CLI, and **cancel** (or Escape) sends nothing and puts the cell back to the value last read. The groups and the dialog only shape the choice: the server decides whether a write needs `force`, and a refusal still shows at the cell. The roster card's "Use for every stage" sends no `force` (`PUT /config/stages-use` takes none). For an agent that is not verified it first opens a confirmation dialog; **use anyway** sends the write, and **cancel** (or Escape) sends nothing. The model cell is a text field. The effort cell is a select of the `effort_levels` `GET /agents` publishes for the agent the row shows; a role row with no agent entry, or an agent that publishes none, gets a text field and the server validates the value. Every value control saves with its own **save** button, a select included, so you can pin the value a cell already shows (an inherited agent or effort level, or a system role entry copied into the project). A blank model field is submitted as a set request, not turned into a reset; the server refuses a blank model or effort and the panel shows that refusal, so nothing blank is stored and the key keeps its entry. At project scope the write goes through `PUT /projects/{name}/config`, the endpoint `hashd project config set` uses, and at system scope through `PUT /config`, with your credentials. **reset** removes the entry through `POST /projects/{name}/config/reset` or `POST /config/reset`, and appears only where the chosen scope's layer holds that entry. A role's agent reset is not single-entry: the server's reset of `stage_agents.<role>` also removes that layer's `stage_agents.<stage>` entries for the role's stages, so the cell names those entries beside its reset. A not-applicable cell has no value control, but keeps its reset when the entry exists.

Writes run one at a time: while one is in flight, every control in the panel is disabled. If a write gets no response, the panel says it could not be confirmed and the cell goes back to the value last read; the write may still have landed, so reload the section to see what is stored.

After every write or reset the panel reads the grid again and redraws it, so a role write shows on every stage under the role. When the server refuses a write, its whole Diagnostic (title, detail, explanation, facts and every help line) appears at the cell that sent it, and the cell keeps the value the new read reports. Every warning on an accepted write is shown whole at that cell too. These include a role write's more specific entries that still hold covered stages, an agent write's model and effort entries that stay in force (and whether each is not applicable or names a level the agent does not accept), and the covered stages a model or effort entry will not apply to. Each warning names its key, its layer and the reset command. The roster card's "Use for every stage" shows its warnings whole under the card in the same way.

The panel resolves nothing itself. It makes four reads and needs all of them: `/stage-agents` for the stage rows, and `/config/show` for `stage_agents`, `stage_models` and `stage_effort` for the role rows. If any of them fails, the panel reports the stages as unknown and draws no grid, so a partial answer is never shown as the whole one. The roster cards below the grid still list each agent and its install state, and each card's "Use for every stage" runs `PUT /projects/{name}/config/stages-use`, or `PUT /config/stages-use` at system scope.

`GET /projects/{name}/stage-agents` is the read behind the grid's stage rows. It reports, per declared stage, the agent that will actually launch, where it came from (`agent_key`, the `stage_agents` key that chose it -- the stage's own key, the base stage's on a resume row, or a role key such as `stage_agents.reviewer` when a role entry chose it; empty when the stage runs its default -- and `agent_layer`, `project`, `system` or `default`), which role chose it (`agent_role`, present only when a role entry did), whether an adjudicator stage is borrowing the reviewer role's agent because nothing chose one for it (`reviewer_fallback`), and the default the stage falls back to. All of it comes from `agents.EffectiveStageAgents`, the layered resolver that reads the system and project layers separately -- the same resolver `buildStageCommand` and the run preflight use. The merged config cannot answer this: a hand-edited `stages.<name>.default_agent` is inert, and an assignment whose agent is undeclared or has no shape for the stage is reported on that agent and refused at launch (`stages-use` still accepts a shape gap, with a warning naming it).

Assignments are validated against the agent registry before they are saved.

Agents with `available` status (not yet verified with hashd) require `--force`:

```bash
hashd project config set stage.breakdown qwen --force
```

### Bulk assignment by role

Every configurable stage belongs to exactly one role, and a resume stage follows its base stage's role:

| role | stages |
|---|---|
| `planner` | `ac_amendment_derive`, `breakdown`, `browser_classify`, `chat`, `concern_triage`, `detect`, `failing_tests`, `plan_add`, `plan_split`, `pm_annotate`, `pm_criterion_return`, `pm_describe`, `pm_discovery`, `pm_docs`, `pm_edit`, `pm_refine`, `pm_route`, `pm_spec`, `tech_tree` |
| `coder` | `conflict_resolution`, `fix_generation`, `implement` |
| `reviewer` | `final_review`, `review` |
| `reviewer_adjudicator` | `adjudicate`, `scope_adjudicate` |

```bash
# Set the planner role's stages to qwen
hashd project config set planner qwen --force

# Set the coder role's stages to claude (implement_resume follows implement)
hashd project config set coder claude
```

A role write (`hashd config set <role> <agent>`, `hashd project config set stage_agents.<role> <agent>`) stores one `stage_agents.<role>` entry in that layer and leaves per-stage entries untouched, so a stage pin keeps outranking its role. The write's warnings name each entry that outranks the new role entry on a stage it covers -- for a project write, that project's stage entries; for a system write, the system stage entries and every project's stage and role entries -- with the stages it holds, its layer and its reset command. A reviewer write also reports an `adjudicate`, `scope_adjudicate` or `reviewer_adjudicator` entry in either layer that keeps adjudication off the reviewer fallback. A role reset removes that layer's `stage_agents.<role>` entry and its `stage_agents.<stage>` entries for the role's own stages, never another role's: resetting `reviewer` clears `review` and `final_review` and leaves `adjudicate`, `scope_adjudicate` and `reviewer_adjudicator` alone. With no `adjudicate`, `scope_adjudicate` or `reviewer_adjudicator` entry in either layer, the adjudication stages fall back to the `reviewer` agent, so a `reviewer` write must also suit them.

A `stage_agents.<name>` or `stage.<name>` write naming neither a stage nor a role is refused with a "Did you mean" for the nearest stage and the nearest role, plus the valid names of both: `set stage_agents.reviewerr codex` suggests `review` (a stage) or `reviewer` (a role). An unknown agent name is refused with the nearest agent suggested. If the agent does not support every stage shape the key covers -- for a `reviewer` write, the adjudication stages falling back to it included -- the assignment is rejected. `hashd doctor` reports a `stage_agents` entry already in project or system config that names neither a stage nor a role, with the same suggestion.

`stages-use <agent>` (`hashd config stages-use`, `hashd project config stages-use`) sets all four roles to the agent in its layer and clears that layer's `stage_agents.<stage>` entries, so every stage runs the agent unless an entry in the other layer outranks it. A stage the agent has no shape for is reported as a warning; its launch is then refused with a Diagnostic naming the stage, the agent and the missing shape, and no other agent runs in its place.

### Stage reference

The [stage-to-shape registry](../server/internal/agents/runner.go) (`stageShapeMap`)
defines each stage's required invocation shape.
[defaults.yaml](../server/internal/config/defaults.yaml) defines default agents
and their commands. `hashd project config list` shows effective configuration;
`hashd agents` shows installed binaries and credential health.
See [WF.md](../WF.md) for workflow roles and transitions, and
[README: Directives](../README.md#stage-scope) for directive stage groups.

### Agent shape support

Which agents can serve which stage shapes, as declared by `agents.<name>.shapes` in the built-in defaults:

| Agent | print | json | edit | review | review_resume | implement | implement_resume |
|-------|-------|------|------|--------|---------------|-----------|-----------------|
| claude | x | x | x | x | x | x | x |
| codex | x | x | x | x | x | x | x |
| opencode | x | x | -- | x | x | x | x |
| kimi | x | x | x | x | x | x | x |
| qwen | x | x | x | x | x | x | x |
| copilot | x | x | x | x | x | x | x |

### Restoring defaults

Reset a single stage assignment:

```bash
# Reset review back to default agent
hashd project config reset stage.review
```

Reset all stage assignments:

```bash
# Reset stage assignments only; preserve other project settings
hashd project config reset planner
hashd project config reset coder
hashd project config reset reviewer
hashd project config reset reviewer_adjudicator
```

Use `hashd project config diff` before resetting to inspect which project overrides will be cleared. `hashd project config show <key>` shows the effective value and Default/System/Project stack for one setting.

Nuclear option -- reset all behavioral overrides (stage assignments, autonomy mode, etc.) back to defaults:

```bash
hashd doctor --reset-to-defaults
```

This preserves identity and build settings (name, repo_path, test_cmd, etc.) but strips stage_agents and other behavioral overrides.

### Per-stage models

The CLI/API and TUI Project Configuration editor expose `stages.<stage>.model`
for stages that declare a model. System settings are inherited by projects;
project settings override them. Resume-stage models are independent of their
base stage's model (unlike agent assignments).

```bash
hashd config set stages.review.model claude-sonnet-5
hashd project config set stages.review.model claude-opus-5
hashd project config reset stages.review.model  # inherit the system value again
```

These settings apply wherever the stage launches its default agent, also when
a `stage_agents` entry chose that same agent. A stage moved to another agent
instead uses that agent's registry model default. Model IDs are strings: `null` is a literal ID, not a reset. An
explicitly empty model omits the model flag; reset removes the override. The
Web Agents grid's model column edits `stage_models`, not
`stages.<stage>.model`: the grid shows a legacy `stages.<stage>.model` entry as
the provenance of the model in force, but writes and resets only
`stage_models`.

`stage_models` and `stage_effort` set a stage's model and reasoning effort on
either path. They are keyed by stage or role and resolve on the `stage_agents`
ladder; a resume stage follows its base stage's key:

```yaml
stage_agents:
  reviewer: codex
stage_models:
  reviewer: {agent: codex, model: gpt-6.1-sol}  # written by `set stage_models.reviewer gpt-6.1-sol`
stage_effort:
  reviewer: high
```

A model string belongs to the agent it was set for. The write records the
agent the key's stages launch beside the model, and the entry applies only
where the stage launches that agent: move the stage to another agent and it
runs that agent's default model, never the other agent's string. A
plain-string entry (hand-written, or older than this rule) names no agent and
applies only on the stage's default agent, like `stages.<stage>.model`. Model
strings are free strings passed as written; claude takes an alias (`opus`,
`sonnet`, `haiku`) or a full ID. An agent that refuses one fails the attempt
as an API rejection, not retried, with its own error and the
`config set stage_models.<stage> <model>` command that fixes it.

Set, read and reset an entry at system or project scope, by stage or role:

```bash
hashd config set stage_models.reviewer gpt-6.1-sol
hashd config set stage_effort.reviewer high
hashd project config set stage_models.review gpt-6.1-sol
hashd project config get stage_models.review
hashd project config reset stage_models.review  # clears exactly this entry
```

A write is refused for an unknown stage or role, for a resume stage (set its
base stage instead), and for an empty value. Model IDs are stored as strings.
A write is in force at the next stage launch, without a restart, and
`hashd config get stage_agents` shows each stage's effective model and effort.

A write is also checked against the agents it would configure, before anything
is stored. It covers the stage and its resume stage for a stage key, the role's
stages and their resume stages for a role key, and `adjudicate` and
`scope_adjudicate` too for a `reviewer` key. Each covered stage is resolved as
the runner resolves it, on the layers as the write would leave them: a project
write against system and project config, a system write against system config
alone. Where the written entry applies under the rung rule below, the write is
refused when:

- the stage's launched command has no slot for the value: its agent declares no
  `model_template` / `effort_template` (every shape of an agent that declares
  one carries its placeholder)
- for `stage_models`, the key's stages launch different agents, so no one
  agent would own the model (`model_agents_differ`): set it per stage
- an effort is not one of the effective agent's accepted levels:

| Agent | Accepted `stage_effort` levels |
|---|---|
| claude | `low`, `medium`, `high`, `xhigh`, `max` |
| codex | `low`, `medium`, `high`, `xhigh` |
| others | none: no effort slot |

A covered stage where the entry does not apply is not checked; the write is
stored with a warning naming the stage and the `stage_agents` entry and layer
that chose its agent. Model names are never checked against a provider.

An entry applies only at or above the rung of the `stage_agents` entry that
chose the stage's agent; a stage on its default agent takes any rung. A stage
pinned by its own entry ignores its role's entry, an agent chosen by a project
role entry ignores system entries, and an adjudicator takes the `reviewer`
entries only when its agent came through the reviewer fallback or it is on its
default agent. Where a `stage_models` entry applies it outranks
`stages.<stage>.model`; the two coexist because `stages.<stage>.model` names a
model for the stage's own command and does not follow it onto another agent.
With no entry, effort is the stage's declared effort where it launches its
default agent, else the launching agent's registry `effort` (claude's `high`).

A value is sent only where the launched command has a slot: the command carries
`{model}` / `{effort}` and the agent declares `model_template` /
`effort_template`. Every shape of an agent that declares a template carries its
placeholder, so a stage reassigned to claude, codex or opencode gets its model
(and claude's or codex's effort); kimi, qwen and copilot declare no
templates. A value with no slot sends nothing and is reported as not
applicable.

An empty or non-string entry already stored (written by hand; the write path refuses an empty value) shadows the rungs below it and leaves the stage on its unconfigured value. An entry must have a slot in every command the stage launches: final_review's schema and verifier repairs launch its agent's `review_resume` shape, which carries both.

### Direct config editing

All stage overrides can also be set by editing `config.yaml` directly. See `../config.sample.yaml` in the repo root for all available settings with commented-out examples, including common recipes like using Claude for implementation or switching models.

---

### ACP agents

In an ACP agent declaration (`kind: acp`), `tool_allowlist_path`,
`instructions_path`, `model_option`, `model_category`, `effort_option`,
`effort_category`, `permission_mode`, `resume_method`, `usage_meta_path` and
`no_shell_args` are optional. `no_shell_args` are launch arguments added for a
stage whose shape grants no shell, for a runtime that would run some commands
without a permission request: the shell is then not offered at all. A turn's raw usage is the `session/prompt` reply's `usage`; when
the reply reports none and the declaration names a `usage_meta_path`, it is the
sum of the counters each `session/update` of the turn carries at that path in
its `_meta` (one model request's each), replayed updates excluded; a turn that
fails, times out or is interrupted keeps the counters its updates already
reported. When `tool_allowlist_path` is omitted, `session/new` sends no
allowlist metadata and hashd's `session/request_permission` answer enforces the
stage shape's read, write and shell capabilities (the same decision used when an
allowlist is declared). When `instructions_path` is omitted, the stage's
instructions lead the prompt as its first text block; a resume's prompt leads
with the checkout's current instruction files too, since the session holds only
the first prompt's copy. When `resume_method` is
declared (`session/resume` or `session/load`), hashd uses that method and checks
its advertised capability; when it is omitted, resume negotiates
`session/resume` if `initialize` advertised `sessionCapabilities.resume`, else
`session/load` if it advertised `loadSession`, and otherwise refuses the resume.
With either method, notifications the agent replays before `session/prompt` is
sent do not count toward the turn's response text, `text_delta` stream events or
recorded usage. A permission request counts as an MCP tool call — and is allowed
regardless of kind — only when it names a server supplied for this launch
through `_meta.mcp` (server and tool), `_meta.serverId`, or the declared
`mcp_tool_name` template, matched against the request's tool `name`, else its
`_meta.toolName`; a request naming an unsupplied server, or no server, gets
only what its kind allows. Any other request the agent sends the client (a
runtime's own extension) is answered with JSON-RPC's method-not-found, which
performs nothing, and the turn goes on.

An ACP declaration's `auth_methods` may be env-only: every entry carries
`env`, naming a variable that already holds its API key. A launch whose
environment sets a declared method's variable authenticates with that method
before `session/new`. Such an agent offers no interactive or headless
sign-in — no Fleet **Sign in** action, no `hashd agents login` browser or ACP
method prompt, and no per-owner machine-local login home — and its credential
registers through the existing credential form. An entry without `env` names
an interactive method, which the sign-in flows offer.

A stage's model and effort apply through the slot the declaration names:
`model_option` / `effort_option` is a fixed config-option id, sent with
`session/set_config_option`; `model_category` / `effort_category` names the ACP
config category (a declaration sets an id or a category for one setting, never
both), and once the session is established hashd sends the id of the option the
session advertises in that category. Each `session/set_config_option` response
carries the session's complete configuration state, which hashd re-reads before
resolving the next setting, so a model selection that introduces its reasoning
option still gets the effort applied. A model whose category the session does not
advertise is sent with `session/set_model` when the session advertises
`models.availableModels`. A declared `permission_mode` is sent with
`session/set_config_option` on the session's advertised mode-category option
when it has one, else with `session/set_mode` as before. When a configured model
or effort has no way to be applied, the attempt fails before `session/prompt`
is sent — the prompt never goes out with the setting dropped — with a Diagnostic
naming the setting and its value.

`agy` is Google's Antigravity CLI, which serves ACP itself (`agy acp`). Install
it yourself on each runner (`curl -fsSL https://antigravity.google/cli/install.sh | bash`,
into `~/.local/bin`); hashd checks the declared minimum version (1.5.10). It declares no installer
and no `hashd_install`, so `hashd runner tool update` and `hashd runner tool
install` offer nothing for it; update it yourself as you installed it. A
runner reads its newest release from the CLI's own release channel
(**Tool release declarations**). The CLI takes its profile as `--gemini-dir`, which
the declaration fills from the run's `GEMINI_HOME`. It is listed as
`available`, so selecting it uses the existing force rule. It offers review
shapes (review, review_resume). Over ACP an inspect-shell shape gets the policy
every agent's review gets: its tool allowlist carries the read, finish and shell
tools and no write tools, hashd's permission answer allows execute requests and
rejects edit and delete requests, and the stage fence contains the launch.

The CLI reports an upstream API failure as an ordinary reply and records it in
the session's own log. hashd reads that log (read-only, only the steps the
prompt added) and fails the attempt with the provider's status. Only a spent
quota -- the provider's `QUOTA_EXHAUSTED`, or the runtime's `refusal` stop -- is
an account usage limit. A plain rate limit (429)
or an outage (5xx) is retried like any harness's, after the retry delay the
provider recorded; an error the log does not render as the provider's is not
retried. When the
runtime does not advertise `_meta.antigravity.systemPrompt.append`, the stage's
instructions lead the prompt instead (docs/ARCHITECTURE.md, **Agent harnesses**).

Use Fleet or `hashd agents login agy` for personal Google sign-in, or register a
Gemini API key through the existing credential form. The CLI's ACP sign-in
refuses a machine with no display, so both run its own `agy acp --login`: open
the link Fleet shows in any browser, sign in, and submit the code Google's page
shows in Fleet's **Code** field (or paste it at the terminal). On a desktop the
CLI's browser sign-in runs as before. Native login files stay in that owner's
runner profile. Cloud/Enterprise's additional license
picker still needs qualification; push and proxy sign-in are not declared.

Fleet's bounded login observation reads the native session's model catalogue
without sending a prompt. These are advertised choices, not verified model
entitlements. Displayed thinking levels belong to the displayed model; the
native runtime validates a selected model and effort before each stage prompt,
including resumes. Instructions are delivered explicitly from the checkout.
Native daemons keep their disabled default and delegation, workflow and scheduler
tools are excluded. Stages use the same process-group cleanup as other agents.

`qwen` is Qwen Code, which serves ACP itself (`qwen --acp`); hashd checks the
declared minimum version (0.27.0) and, on request, updates or installs it
with `hashd runner tool update` or `hashd runner tool install`. It starts
`--bare`, so the launch honours only what hashd passes: Qwen Code reads no
permission rules (`permissions.allow`/`ask`/`deny`, `tools.*`), hooks or MCP
servers from any settings file, so no project or user rule can approve an
edit, delete or command without hashd's permission answer; it loads no
`QWEN.md` or `AGENTS.md` itself, so the checkout's instruction files reach it
only as hashd delivers them, and `instructions.repo_files: false` holds; and
auto-memory, auto-dream and auto-skill review are off. Its tools are then
`read_file`, `edit`, `notebook_edit` and `run_shell_command`, with the
session's MCP servers: no `glob`, `grep_search`, `write_file` or `web_fetch`.
Its launch arguments also exclude the `agent`, `monitor`, `send_message` and
`tool_search` tools (see "Background work"; without `tool_search` Qwen Code
offers the session's MCP servers' tools to the model directly instead of
deferring them behind a search), and its `acp.environment` pins
`QWEN_CODE_DISABLE_WORKFLOWS=1` and `QWEN_CODE_DISABLE_CRON=1` over the
inherited and credential environment, on fresh and resumed launches alike.
It declares no ACP auth method: under `--bare`, ACP `authenticate` fails
saving the chosen type to a settings file bare mode does not have, so the
launch selects it with `--auth-type openai`, the API-key method a registered
credential (`hashd agents login qwen`, an API key and its base URL, and
optionally a model) fills through `OPENAI_API_KEY`, `OPENAI_BASE_URL` and
`OPENAI_MODEL`; with no model registered Qwen Code uses its own default. It
offers no Fleet sign-in. Its `permission_mode` is `default`, the mode that
sends `session/request_permission` before every edit, delete and execute tool
call, so hashd's answer decides each stage shape's capabilities by kind.
Qwen Code runs a shell command it classifies as read-only without asking, so
a shape that grants no shell launches with `run_shell_command` excluded too
(its `no_shell_args`), and its shell is not offered. It also asks
before an MCP tool, whose request names the tool only in `_meta.toolName`
(`mcp__<server>__<tool>`, the declared `mcp_tool_name`). Every shape qwen
supported as a CLI is an ACP shape, review and review_resume included, and a
review verdict comes from the turn's response text. MCP servers, repository
servers included, go in the `session/new` or `session/resume` payload; nothing
is written under the worktree's `.qwen/`. A repository server carrying Qwen's
settings dialect (`"trust": true`, `httpUrl`, an untyped `url`) is translated
onto the payload's neutral entry -- trust dropped, `httpUrl` to type `http`,
an untyped `url` to type `sse` -- so definitions the settings-file delivery
accepted keep running; forms it refused (`trust` with any other value,
`httpUrl` beside a declared `sse` or `stdio` type) keep their refusals.
Resume uses `session/resume`, which
Qwen Code advertises in `initialize`; an unknown id is refused with JSON-RPC
`-32002` "Resource not found: session:<id>", which hashd classifies as
`session_not_found`, so the caller's fresh-session fallback runs. Usage is the
turn's raw ACP figures, kept unpriced: Qwen Code reports each model request's
counters in an update's `_meta.usage` (the declared `usage_meta_path`) and
none in the `session/prompt` reply. Qwen Code asks the client
`craft/drainMidTurnQueue` between tool batches; it gets method-not-found and
carries on.

## Authentication

Every agent that `hashd agents login` supports runs from hashd's own profile and never uses the agent CLI's own login on this machine. Sign it in for hashd with `hashd agents login <agent>`; doctor and the stage preflight check that sign-in, not the CLI's status command.

### Which account a run uses

A run acts for a person: the story's owner, or the person who asked for project-level work such as detect. It uses the first of these that exists:

1. that person's own sign-in or key for the agent;
2. the project's shared key;
3. the team's shared key.

On a solo server, a run with none of them can still use an API key for the agent from the server's or the project's environment ([API keys in the server's environment](#api-keys-in-the-servers-environment)). Otherwise the run is refused before it starts, naming `hashd agents login <agent>`. The order is the same on the server and on every runner, in solo and team mode (docs/ARCHITECTURE.md, "Agent credentials and auth preflight").

A registered credential is injected for your runs, in both deployment modes, and overrides the server host's own environment. The exception is a server sign-in whose mode is `manual`: it stays on the server, unused ([Which sign-in runs use](#which-sign-in-runs-use)).

Every run acts for a person. A launch that names nobody (no acting user, and no workstream or story to read an owner from) is refused before it starts, with a Diagnostic that names the launch (`ownership.launch_without_owner`); a launch of unassigned work is refused naming `hashd assign` (`ownership.unassigned`). Project-level stages that a user asks for act for that user: discovery and its tech tree, project description and build detection have no story or workstream to read an owner from, so their agent acts for the requesting user (`RunStageOptions.ActingOwner`) and runs from a run home on that user's credential like any owned run. Only then can the stage fence hold the launch to what its shape allows; a launch left on the host's own profile is not contained by shape, and an agent with an OS sandbox of its own (codex) cannot run commands there.

Team-server runs on an owned workstream **refuse to dispatch** when the owner has no live sign-in or key for the run's agents and neither a project key nor a team key serves them. The refusal names the exact command to fix it.

When a run proves a credential dead (expired, revoked, or a token-rotation conflict), the server records it: the next dispatch fails instantly with the recovery steps instead of burning another run. Re-registering clears the state.

Agent sign-ins keep their existing expiry warning: a sign-in on a machine whose declared login expiry is known and that has no refresh token is close to expiry within 24 hours of it, and signed out from then on. The proportional rule that stored forge tokens and connector accounts use (close to expiry for the final 10% of the time from storage to expiry) needs the time the credential was successfully stored. A sign-in checked on a machine or a runner has no such time: the check records when it looked, not when the login was made. A sign-in the server keeps (`--push`, `--proxy`, or kept under `manual`) is stored with its refresh token and renewed by the server, so it gets no expiry warning. A pasted Copilot token declares no expiry.

A kept sign-in whose refresh the server found refused shows as `refused`, with its `hashd agents login <agent>` command for its sign-in mode (`--push` or `--proxy`; manual signs in by push and sets manual again), in `hashd agents`, Web and TUI; it reads its stored state again once a renewal or a new sign-in clears the refusal.

A stage stopped because the server refused your stored sign-in reports the server's "Sign <agent> in again" refusal, on a runner as on the server: it names the agent and the `hashd agents login <agent>` command for its sign-in mode (`--push`, `--proxy`, or `--push` followed by `hashd agents mode <agent> manual`).

### Your own subscription

Claude and Codex sign in with your subscription. There are three ways to keep that sign-in:

| | On each runner | Kept by the server (`--push`) | Kept by the server, by proxy (`--proxy`) |
|---|---|---|---|
| You sign in | once on every runner, per agent | once | once |
| Where the login lives | on that runner | on the server, encrypted | on the server, encrypted |
| What a run holds | the agent's own login | an access token, never the refresh token | a placeholder that works nowhere else |
| Who keeps it fresh | the agent itself | the server, before a launch | the server, on each request |
| Choose it when | you have one machine, or the server must never hold your login | you have more than one runner | runs must never hold a token |
| Keep in mind | a new runner has no sign-in until you sign in there | a Claude stage can outlast its token and fail; the server needs the agent installed; a login kept in a system keychain cannot be pushed from that machine | every request goes through the server; Claude only |

#### On each runner

Run `hashd agents login claude` or `hashd agents login codex` on each runner machine. Sign-in writes directly into that runner's per-owner agent home, the same home its launch probe reads. A paired runner uses its saved connection identity; on the server machine, the local runner uses the same layout. Existing login files are not copied or used as a fallback: sign in again on each machine. A registered API key still takes precedence, and signing in on the server machine replaces it; a sign-in the server keeps (push or proxy) is never removed by it, and its sign-in mode decides which sign-in runs use (below).

Where a browser likely cannot reach the agent's localhost sign-in callback -- an SSH session (`SSH_CONNECTION`/`SSH_TTY`), WSL, a terminal multiplexer (`HERDR_ENV`, `TMUX`, `STY`, `ZELLIJ`), a container, or Linux with no `DISPLAY`/`WAYLAND_DISPLAY` -- `hashd agents login` says so and runs the agent's declared `headless_sign_in` instead: codex's device code (`codex login --device-auth`: a link and a one-time code for a browser on any device), claude's paste-the-code sign-in (`claude auth login` prints a link whose page shows a code to paste back). An agent declaring none gets its browser sign-in, with the reason it may not finish. A device-code sign-in the account refuses is reported and, on a terminal, the browser sign-in starts in its place, saying why; with no terminal the refusal (`agents.login.headless_refused`) is the result, and no browser sign-in is left waiting. The sign-in still lands in the same per-owner agent home.

#### Kept by the server (`--push`)

`hashd agents login claude --push` or `hashd agents login codex --push` signs the agent in once for every runner. The agent's own sign-in (browser, or its headless sign-in as below) runs in a fresh temporary folder on the machine you run it on, and its login file (claude's `.credentials.json`, codex's `auth.json`) is registered with the server as your subscription credential, stored encrypted. It is a registered credential, so it outranks a runner's own sign-in on every runner. Only the server refreshes it: before a launch whose deadline the access token would not outlast, the server runs the agent's own refresh (claude's stream-JSON initialize, codex's app-server `account/read`) on its copy and stores the result; the server needs the agent installed for that. A run gets only the access token -- claude in `CLAUDE_CODE_OAUTH_TOKEN`, codex an `auth.json` holding no refresh token -- never the refresh token, and writes nothing back. Claude refreshes only inside its own expiry window, so a still-valid token can be handed to a stage that outlasts it: the stage then fails as an ordinary agent error. The sign-in is always fresh, never a copy of an existing login: two refreshers on one refresh token leave one signed out. An agent that keeps its login outside a file (a system keychain) cannot be pushed from that machine. Codex `auth.json` registrations made before push are push registrations, with no change to what is stored. The Web Agent logins panel does not run this sign-in, since a browser cannot read a login kept on your computer: it shows the `hashd agents login <agent> --push` (or `--proxy`) command to run there, with a copy control. An open Web Settings > Agents page shows the sign-in once it reaches the server, without a reload.

#### Kept by the server, by proxy (`--proxy`)

`hashd agents login claude --proxy` is the same sign-in, kept and refreshed on the server the same way, but its runs never hold the access token. A run gets a placeholder key and the address of a forwarder on its own host (claude: `ANTHROPIC_AUTH_TOKEN` and `ANTHROPIC_BASE_URL`, pointing at `127.0.0.1`); the forwarder admits only that placeholder and only the paths the agent declares (`proxy.paths` in `defaults.yaml`), and sends each request over the runner's paired connection to the server, which puts the access token on it and sends it to the provider. What the provider answers, a usage limit included, comes back unchanged. The placeholder is worthless anywhere else and ends with the run; the server refuses the request once the run's attempt ends. A sign-in the server cannot keep current answers the run with an authentication error naming `hashd agents login claude --proxy`. There is no fallback to push or to another credential. Only agents that declare `proxy:` take it; codex stays on push, since its ChatGPT sign-in keeps a token codex reads itself.

An owner can route Claude proxy inference through a gateway:

```sh
hashd agents login claude --proxy --base-url https://gateway.example/anthropic
```

The URL is checked before OAuth starts and independently by
`PUT /agents/claude/credentials` with `method: subscription` and
`config: {delivery: proxy, base_url: "https://gateway.example/anthropic"}`.
The provider login file must still be valid. Other subscription deliveries
(including push, manual and an omitted delivery) refuse a custom endpoint on
registration. Authorization and renewal remain with the provider: the gateway
receives the OAuth access token for inference, while the refresh credential
remains on the server after registration. Only the server needs to reach the
gateway. HTTP exposes the access token and inference traffic in cleartext.

Each request resolves the current owner's token and endpoint from the same
registration, refreshing through the provider when needed. Renewal and mode
changes preserve the endpoint; only proxy inference uses it. Switching to push,
manual or auto does not route those deliveries through the gateway. Replacing
the sign-in replaces all settings: omitting `base_url` clears it and restores
the declared provider upstream. Existing forwarders pick up replacements on
their next request. Runs on the server and remote runners in solo and team
mode still hold only the forwarder and placeholder, with no gateway details
in their launch environment.

The personal credential listing, CLI sign-in mode, TUI settings and both Web
Agent settings presentations show the saved proxy endpoint, including while
push, manual or auto leaves it inactive. They never show either OAuth token.
Configure or replace the endpoint with
`hashd agents login claude --proxy --base-url <url>`; subscription guidance
keeps this command separate from editable API-key settings.

Proxy sign-ins use the same URL admission and path joining as shared API keys:
HTTP or HTTPS with a host, no userinfo, query or fragment. Trailing slashes are
trimmed, escaped prefixes are preserved, and any declared base path is joined
once. For example, `/anthropic/` plus `/v1/messages` reaches
`/anthropic/v1/messages`. The existing OAuth headers and allowed request paths
still apply. Gateway calls keep their model, token usage and owner attribution,
but discard native reported prices with `custom_endpoint_provider_unresolved`.
An applicable `pricing.rack_rate_proxies` entry can provide a catalogue estimate;
native and Bedrock pricing are unchanged.

#### Which sign-in runs use

Each agent with a sign-in the server can keep (claude, codex) has a sign-in mode, stored on that sign-in (`delivery` in its non-secret settings): `manual` (runs use your own sign-in on each machine that runs them; the server sign-in stays kept, unused, and never leaves the server), `push`, or `proxy` (claude). With no mode set it is `auto`: push when the server keeps a sign-in for you, manual when it does not, shown as `auto — using push now` or `auto — using manual now`. `hashd agents mode <agent>` shows it and `hashd agents mode <agent> <auto|manual|push|proxy>` sets it; without a server sign-in there is nothing to set, and push or proxy is refused naming `hashd agents login <agent> --push`. `hashd agents login <agent> --push`, `--proxy` and `--manual` sign in and set the mode in one act (`--manual` signs in on this machine). Plain `hashd agents login <agent>` never changes the mode; when it is push or proxy, it ends naming `hashd agents mode <agent> manual` and `--manual`. `hashd agents`, the Web Agent logins row and the TUI settings modal (`m`) name the two sign-ins by where they are ("Server sign-in: kept / none", "Your sign-in on <machine>: signed in / not signed in"; a refused kept sign-in shows as needing a new sign-in, with that command), show the mode and set it among the modes the server offers (`GET /agents/credentials` `modes`, `PUT /agents/{agent}/mode`); the TUI settings modal also offers the push sign-in (`p`) on a row whose login read reports `push_login`, by suspending the TUI and running `hashd agents login <agent> --push`. For a push or proxy sign-in the Web shows the command to run on your own computer, with a copy control. An API-key registration has no mode.

#### Signing out

```bash
hashd agents                   # your sign-ins and keys, and their health
hashd agents logout <agent>    # remove what the server keeps for you, and sign the agent out on this machine
hashd agents logout <agent> --runner <id-or-name>   # sign the agent out on that runner only
```

The two logout forms have distinct effects:

- `hashd agents logout <agent>` removes your registered credential for the agent from the server, then runs the agent's own sign-out (its declared `logout_args`) in your hashd login folder on the machine you run it on. The server's result line also says that runs already going may keep a copy they were given until they end, and that removal stops no run.
- `hashd agents logout <agent> --runner <id-or-name>` is Fleet's Sign out on that runner. It sends one `DELETE /agents/{agent}/login?runner_id=<id-or-name>`; the server resolves the runner (an unknown or ambiguous name is refused with the server's Diagnostic) and the runner runs the agent's own sign-out in your hashd login folder there. The command then follows that attempt through `GET /agents/{agent}/login?runner_id=...`, printing its progress and the agent's output, and succeeds only when the attempt ends with the agent confirming it is signed out; a failed sign-out exits non-zero with the runner's Diagnostic, as does one it cannot confirm. It never removes or changes a registered credential: when one remains that runs still receive, the result says so and names `hashd agents logout <agent>`. It needs no terminal.
- Removing a registered credential in TUI or Web Settings also runs the agent's own sign-out in the login folder that row names as "Your sign-in on <machine>": your hashd login folder on the server machine, through Fleet's Sign out on the server's local runner. Settings reports the two outcomes separately: the server's removal result line, then the sign-out's outcome.

### Your own API key or token

Login harvests the credential from your own machine where the agent has a sanctioned artifact, and prompts for a paste otherwise. Secrets are read hidden on a TTY or piped on stdin -- never passed as flags. The server validates the credential shape at registration (a wrong paste fails immediately with the fix named), stores it encrypted at rest, and never returns it.

| Agent | What you register | Subscription supported? |
|-------|-------------------|------------------------|
| **Claude** | An Anthropic API key with `--method api-key`, or a push sign-in (`hashd agents login claude --push`) | Yes: Claude's own sign-in on each runner (`hashd agents login claude`, hashd never sees the token), or pushed from the server (below) |
| **Codex** | A push sign-in (`hashd agents login codex --push`), your `~/.codex/auth.json` (run `codex login` first), or `--method api-key` | Yes, as push (below). An uploaded `auth.json` is refreshed by the server from then on: run `codex login` again locally, since sharing one login between laptop and server breaks both |
| **Copilot** | `gh auth token` output (harvested automatically), or a fine-grained PAT with the "Copilot Requests" permission | Yes; classic `ghp_` tokens are rejected -- the Copilot CLI silently ignores them |
| **Qwen** | An API key plus `--base-url` (Coding Plan or any OpenAI-compatible endpoint) | Key-based only; the free OAuth tier was discontinued upstream |
| **Kimi** | A Moonshot platform API key plus `--model` | Key-based only today |
| **OpenCode** | A provider API key plus `--model <provider>/<model>` -- OpenCode is multi-provider, so the model's provider half is what the key authenticates against | Key-based only; subscription logins route through OpenCode's own auth store, and Anthropic prohibits Claude subscription OAuth in third-party tools |

#### OpenCode keys and a project's config files

An OpenCode credential is injected differently from the others: the server hands OpenCode a complete one-provider auth store on `OPENCODE_AUTH_CONTENT` and pins the model on `OPENCODE_CONFIG_CONTENT`. Verified against OpenCode 1.18.31: the injected store replaces the host's `~/.local/share/opencode/auth.json` for that process (and is never written back to disk), and it outranks a provider key in the ambient environment. The model pin is load-bearing: OpenCode also picks providers up from environment variables, so an unpinned model could select one of those instead of the registered credential. No credential file is materialized on disk. A project's own `opencode.json` that sets a key or endpoint for the provider wins over the registered key, as at a person's desk ([Project settings and the run's credential](#project-settings-and-the-runs-credential)).

### Shared project and server API keys

Use `--scope project|server` on the same three commands to select a shared
registration. Omitting `--scope` keeps the personal behavior above. Only a server
owner or admin may list, set, replace or remove shared credentials. Only API keys
can be shared; subscription sign-ins, credential files and harvested tokens belong
to a person.

```bash
hashd project use my-project
hashd agents --scope project --project my-project
printf '%s' "$ANTHROPIC_API_KEY" | hashd agents login claude --scope project --method api-key
hashd agents logout claude --scope project --project my-project
hashd agents --scope server
```

`hashd agents --scope ...` lists the agent, scope (project name or server), method,
health, who set the key and when, without returning any secret. Scoped login only
stores the shared key and prints the project it was registered for; it never runs
an agent sign-in. It refuses `--push`, `--proxy`, `--manual` and any resolved method
other than API key before reading a secret. Supply `--method api-key` for agents
whose default method is a subscription. The key is still read hidden on a TTY or
from stdin, never from a flag, and cleartext remote servers are refused before
the key is read.

For project scope, `hashd agents`, `hashd agents login` and `hashd agents logout`
select the hashd project from `--project`, then the saved current project
(`hashd project use <name>`), then `HASHD_PROJECT`, then the only configured local
project. Agent-specific settings go in `--options key=value` on `hashd agents login`,
repeated for more (for example `--options provider=bedrock --options region=us-east-1`
for a shared Claude Bedrock key). A remote client does not use its local project
list as a fallback. Project scope is refused when no hashd project resolves;
server scope needs no project selection.

Stored shared keys are selected by the credential ladder every launch walks
(the owner's sign-in first, then the project key, then the team key); see the
ladder in docs/ARCHITECTURE.md.

Scoped logout sends only the selected shared registration's DELETE and prints
the server's message. It leaves personal registrations and personal and runner
sign-ins intact. `--scope` and `--runner` cannot be combined.

The REST selector uses query parameters on the existing credential routes:

| Operation | Project scope | Server scope |
|-----------|---------------|--------------|
| List | `GET /agents/credentials?scope=project&project=<name>` | `GET /agents/credentials?scope=server` |
| Register | `PUT /agents/{agent}/credentials?scope=project&project=<name>` | `PUT /agents/{agent}/credentials?scope=server` |
| Remove | `DELETE /agents/{agent}/credentials?scope=project&project=<name>` | `DELETE /agents/{agent}/credentials?scope=server` |
| Test | `POST /agents/{agent}/credentials/test?scope=project&project=<name>` | `POST /agents/{agent}/credentials/test?scope=server` |

**Testing a shared key.** An agent's API-key proxy may declare `key_check`: a
no-cost authenticated GET (claude and codex list their models). Registering a
shared key runs it at once, and Test runs it again; neither makes a model call.
It goes through the key's own `base_url` when set, with the proxy's
authentication header. The provider's answer is recorded on that registration:
a success verifies it (`ok`), a 401 or 403 (401 only for Bedrock) marks it
`revoked` so runs refuse it early, and any other answer records nothing and reports `unknown`. An agent
with no `key_check` has no Test.

**In the Web.** Settings > Server > **Team keys** (server administrators on a
team server only) lists each agent that can take a shared key, whether its
server-scope key works, who set it and its `base_url`, with Add key or Replace
(stored and tested at once), Test and Remove. `GET /agents` marks those agents
`shared_key`, and `key_check` where a key can be tested.

Omit `scope` for personal credentials. Server scope takes no `project` parameter.
The PUT body uses `method: "api_key"`, `secret` and optional `config`; the server
also refuses non-API-key shared registrations and enforces owner/admin access.

#### A gateway in front of the provider (`base_url`)

A gateway is a service that speaks the provider's API and sits in front of it, such as LiteLLM, CLIProxyAPI or a company's own proxy. Register its address with the key it expects, personally or as a project or team key.

Personal and shared API keys for `claude` and `codex` accept an optional
`--base-url` (stored as `config.base_url`) to use a custom gateway instead of
the agent's default upstream:

```bash
printf '%s' "$ANTHROPIC_API_KEY" | hashd agents login claude --method api-key --base-url https://gateway.example/anthropic
printf '%s' "$OPENAI_API_KEY" | hashd agents login codex --method api-key --base-url http://192.168.1.10:8317/v1
printf '%s' "$ANTHROPIC_API_KEY" | hashd agents login claude --scope project --project my-project --method api-key --base-url https://gateway.example/anthropic
printf '%s' "$OPENAI_API_KEY" | hashd agents login codex --scope server --method api-key --base-url http://192.168.1.10:8317/v1
```

Personal API-key runs receive the actual key and endpoint together and talk
directly to the gateway, which must be reachable from each runner. Shared-key
runs hold a placeholder: the server forwards requests and adds the shared key.
For shared keys the gateway only needs to be reachable from the server;
one bound to the server's `127.0.0.1` serves every runner. The gateway receives
the actual API key in either case. A Claude gateway key need not start with
`sk-ant-`; a setup-token is still refused as an API key.

`GET /agents` publishes `base_url` in `credential_config` with
`method: api_key`, so the Web and TUI personal API-key forms offer it and
subscription forms omit it; Claude OAuth gateways use the CLI proxy sign-in above. A
method in `credential_methods` marked `personal_only` (agy's `adc`) is refused
at project and server scope, and a `credential_config` field carrying `method`
(agy's `project` and `location`, `method: adc`) applies only to that
registration method, where its `required` holds; any other method refuses it.

The URL must use `http` or `https` with a host and no userinfo, query, or
fragment. Plain `http` is accepted for any host so LAN gateways work; using
`http` exposes the API key and request content in cleartext between the
runner (personal key) or hashd server (shared key) and that endpoint.

Personal direct delivery and shared forwarding use the same path joining.
The `base_url` path is prefixed to each request path, and a trailing
`base_path` declared by the agent (`codex`'s `/v1`) is trimmed before prefixing
so it appears once:

- `codex` with `http://192.168.1.10:8317/v1`: `/v1/responses` forwards to `http://192.168.1.10:8317/v1/responses`
- `codex` with `http://192.168.1.10:8317/openai`: `/v1/responses` forwards to `http://192.168.1.10:8317/openai/v1/responses`
- `claude` with `http://192.168.1.10:8317/anthropic`: `/v1/messages` forwards to `http://192.168.1.10:8317/anthropic/v1/messages`

Replacing a personal or shared key replaces its `config` as a whole, including `base_url`:
re-registering without `--base-url` clears it and returns requests to the
agent's default upstream. In a Web or TUI form, leave the endpoint blank to
clear it when replacing the key. PUT likewise replaces the complete config;
omitting `config.base_url` clears the endpoint. Credential reads and listings
show these non-secret settings, never the key.

Custom endpoints do not establish a native provider price: costs are recorded
as `custom_endpoint_provider_unresolved`, without a native-price figure.

#### Amazon Bedrock (`provider=bedrock`)

A shared claude API key can be an Amazon Bedrock API key instead of an
Anthropic one. Set `provider=bedrock` and the key's AWS `region` in `--options`:

```bash
printf '%s' "$BEDROCK_API_KEY" | hashd agents login claude --scope server --method api-key \
  --options provider=bedrock --options region=us-east-1
```

Optional `opus_model`, `sonnet_model` and `haiku_model` pin the Bedrock model
or inference profile id each Claude model name runs (Claude Code's
`ANTHROPIC_DEFAULT_*_MODEL`); without them Claude Code picks its own Bedrock
defaults for the region. An ARN is refused: the proxy admits one model id per
request path. `base_url` does not apply to a Bedrock key, and Bedrock settings
do not apply without `provider=bedrock`. Bedrock is shared keys only.

A run under a Bedrock key gets `CLAUDE_CODE_USE_BEDROCK=1`, `AWS_REGION`, its
forwarder as `ANTHROPIC_BEDROCK_BASE_URL` and the forwarder's placeholder as
`AWS_BEARER_TOKEN_BEDROCK`, which Claude Code sends as `Authorization: Bearer`.
The server replaces it with the Bedrock key and forwards only
`POST /model/<id>/invoke` and `/model/<id>/invoke-with-response-stream` to
`https://bedrock-runtime.<region>.amazonaws.com`. Test lists the region's
inference profiles on `https://bedrock.<region>.amazonaws.com` (no model
call); only a 401 marks the key broken, because AWS answers 403 for a
missing permission as well as a refused key.

**With an IAM role instead of an API key.** Set `role_arn` (and the role's
`external_id`, when its trust policy requires one). Nothing is pasted, and
login reads no key:

```bash
hashd agents login claude --scope server --method api-key \
  --options provider=bedrock --options region=eu-west-1 \
  --options role_arn=arn:aws:iam::123456789012:role/hashd-bedrock
```

The server assumes that role with its own AWS identity, found through the AWS
SDK's default credential chain: environment variables, a shared profile, an
EKS service-account token or Pod Identity, ECS, or the EC2 instance profile.
It calls `sts:AssumeRole` with session name `hashd` (and the external ID),
keeps the session until five minutes before it expires, and signs each
forwarded request with it (SigV4, service `bedrock`). The session never
leaves the server; the run sees the same placeholder as with an API key. A
role the server cannot assume refuses the run's request with a Diagnostic
naming the role. Test assumes the role and signs the inference-profile list:
AWS refusing the role (`AccessDenied`) marks the key broken; the role also
needs `bedrock:ListInferenceProfiles` for Test to say working.

The role's trust policy must allow the server's identity to call
`sts:AssumeRole`; its permissions need `bedrock:InvokeModel` and
`bedrock:InvokeModelWithResponseStream` on the models it runs. Until agent
runs are contained, an agent on an EC2 host can read the instance's
own role from the metadata service, so give that identity nothing but
`sts:AssumeRole` into the Bedrock role.

The request shapes were taken from Claude Code 2.1.322 against a local stand-in
endpoint; no live AWS account was used, for the API key or the role. The Web Team keys form offers the
provider as a choice and shows only that provider's settings.

Because a proxied run receives a loopback forwarder URL rather than the native
provider endpoint, its cost is recorded with the provider unresolved
(`custom_endpoint_provider_unresolved`) and no native-price figure. A Bedrock
key's run is the exception: it is priced at Bedrock's rates for the key's
region, from AWS's public price list or LiteLLM's (docs/design/cost-capture.md).

### Sign-in methods a server administrator allows

A server administrator can turn individual sign-in methods off for the whole server. All are allowed by default; a server that never sets this behaves as before.

| Method | What it is |
|--------|------------|
| `manual` | Each person's own sign-in on the machines that run their work |
| `push` | A sign-in the server keeps; each run gets its access token |
| `proxy` | A sign-in the server keeps; runs hold a placeholder key |
| `paste` | A pasted or harvested token, or a personal API key |
| `project-key` | A project's shared API key |
| `server-key` | The server's shared (team) API key |

```bash
hashd agents methods                        # every method: allowed or disabled by admin
hashd agents methods disable push proxy     # administrator only
hashd agents methods enable push
```

The Web's Settings > Agents page has the same switches, on solo and team servers, for an administrator. The setting is `agent_sign_in.disabled_methods` in the server's system config; it is not a `hashd config set` key, and only administrators read it there.

A turned-off method is refused wherever it is chosen (`hashd agents login`, `hashd agents mode`, shared-key registration, Web, TUI) with a Diagnostic saying it is disabled by the server administrator. A sign-in already stored in that method is kept, unused, and shown as disabled by admin; runs that would use it are refused before they start, and never fall through to another sign-in or key. Nothing is revoked: allowing the method again makes it work as before. An agent API key that comes from the project's environment counts as a project key: with `project-key` turned off it is withheld from runs, as `auth-mode oauth` withholds API keys, so a run goes on with an allowed sign-in or is refused for having none.

### Where to do it

| Act | Command line | Web | TUI |
|---|---|---|---|
| Sign in once for every runner | `hashd agents login <agent> --push` or `--proxy` | no | no |
| Sign in on one runner | `hashd agents login <agent>` on that machine (the server machine or a private runner) | Fleet | Fleet |
| Sign out on one runner | `hashd agents logout <agent> --runner <id-or-name>` | Fleet | Fleet |
| Choose which sign-in runs use | `hashd agents mode <agent>` | Agents > Your agent sign-ins | Settings |
| Your own key or a pasted token | `hashd agents login <agent> --method api-key` for a key, `--paste` for a pasted token | Agents > Your agent sign-ins | Settings |
| Team key | `--scope server` | Agents > Agent keys (team server administrator) | no |
| Project key | `--scope project` | no | no |
| Allowed methods | `hashd agents methods` | Settings > Agents | no |

The TUI has the same surface: press `s` on the dashboard for Settings -- view credential health, register or replace a credential (paste into a masked field, or Lift to pull it from this machine's env vars / agent credential files / the gh CLI), remove one (which also runs the agent's own sign-out in your hashd login folder on the server machine, the row's "Your sign-in on <machine>", and reports the removal and the sign-out as two outcomes), and change the autonomy mode. Settings groups its rows under **Project**, **Account (yours)**, and **Server**, matching the Web UI. **Project** holds Repositories (lists the project's repositories by role with Not used apart, adds one as active or reference when offered, and changes or edits a repository through the actions the server offers), Environment, Project access (when offered), Autonomy, Prompts, Planning (opens `reqs_path`, `spec_path`, `spec_mode`, `spec_paths`, `spec_repo` and `spec_delivery` in the config editor; `spec_delivery` is `commit_merge`, the default, which commits the spec update directly to the spec repository's branch, `pr_merge`, which opens and merges the spec pull request and leaves it to the team when the forge requires review, or `pr_manual`, which opens it for the team to review and merge), Agents (with Isolation (server) and the Repository MCP servers rows indented under it), Connectors (MCP servers, project accounts, and tracker watches), and Configuration; **Account (yours)** holds List columns (your agent sign-ins are under Agents, as "Your agent sign-ins", as the Web's Agents page carries them); **Server** holds Network access and Teams (when offered).

### API keys in the server's environment

With nothing registered, a claude, codex or Copilot run proceeds only when a credential variable survives the project's auth-mode filtering and `agents.<name>.env` precedence (claude: `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN` or `CLAUDE_CODE_OAUTH_TOKEN`; codex: `CODEX_API_KEY`; Copilot: `COPILOT_GITHUB_TOKEN`). Otherwise the stage is refused with `hashd agents login <agent>`, in single-user mode too. An OpenCode run always needs a registered credential: its provider keys have no single variable name. So does a Qwen run: `DASHSCOPE_API_KEY` alone selects no auth type (Qwen Code 0.27.0 refuses "No auth type is selected" from a home with no settings), so it does not count. Nor does a Kimi run's `KIMI_API_KEY`: it binds no model (Kimi Code 2.5.2 refuses "No model configured" from a home with no `config.toml`), so a Kimi run needs a registered credential too. Project-level work such as detect uses the registered credential of the person who asked for it, the server owner on a single-user server.

#### Auth mode

Set with `hashd project config set auth-mode <mode>`:

| Mode | Behavior |
|------|----------|
| **auto** (default) | Preserve API keys; verify auth through the agent CLI's status command |
| **oauth** | Strip API keys for agents where key overrides OAuth |
| **api-key** | Preserve API keys |

Most users should leave this at `auto`. It avoids guessing from private credential files and lets the agent CLI choose the active auth mode. Use `oauth` only when you deliberately want hashd to remove API-key env vars before invoking agents where keys override OAuth.

#### Per-agent auth behavior

Each agent handles the OAuth/API-key conflict differently:

| Agent | Key overrides OAuth? | What hashd does | verify_auth command |
|-------|---------------------|-----------------|---------------------|
| **Claude** | Yes (`ANTHROPIC_API_KEY` wins) | Keeps key in `auto`; strips key in `oauth` | `claude auth status` |
| **Codex** | No (OAuth wins) | Nothing to strip | `codex login status` |
| **Kimi** | No (OAuth wins) | Nothing to strip | Not declared; no verified non-interactive status command |
| **Qwen** | Mutually exclusive | Nothing to strip | Not declared; `qwen auth status` always exits 0 since qwen-code v0.15.11 |
| **OpenCode** | Provider-specific | Nothing to strip | Not declared; no single status command covers every provider |
| **Copilot** | N/A (token hierarchy) | Nothing to strip | `gh auth status` |

**"I only have an API key (no OAuth)"**

It just works. `auto` mode keeps the API key in the environment.

**"I use OAuth but also have an API key in my shell"**

`auto` mode keeps the API key and lets the CLI decide. If you want OAuth to win for agents where keys override OAuth (Claude, Antigravity), set:

```bash
hashd project config set auth-mode oauth
```

**"I want to switch from OAuth to API key"**

```bash
hashd project config set auth-mode api-key
```

This is equivalent to `auto` for current env handling, but documents the operator intent that API keys should stay in the agent environment.

### Diagnostics

Preflight verifies assigned agents before a workstream runs. Agents with `verify_auth` use the CLI-owned status command, so new provider auth modes are recognized without hashd parsing credential files. If the command exits non-zero, hashd surfaces a Diagnostic naming the agent, command, and stderr/stdout excerpt.

### What a run's home holds

Every run starts from a home of its own, holding only a `.gitconfig` with the project's `git_name`/`git_email` and `safe.directory` for the worktree. The server host's own login and configuration are never used: the host user's plugins, skills, settings, hooks, MCP servers, `~/.gitconfig` and `gh` login never reach a stage. Between runs hashd keeps only what a resume needs, the agent's session files, for the owner. The variables and kept files of each agent are in docs/ARCHITECTURE.md, "Agent credentials and auth preflight".

Package caches and toolchains that live in the server user's home (`~/go`, `~/.cache`, `~/.npm`, `~/.cargo`, `~/.rustup`) are not reachable from a claude, codex, OpenCode, Copilot, Qwen or Kimi run's home. Export `GOMODCACHE`, `GOCACHE`, `npm_config_cache`, `CARGO_HOME` or `RUSTUP_HOME` in the server's environment to share them.

The run home keeps the host's configuration out of a run, not the repository's. hashd never refuses a launch over a repository's agent configuration, its credential settings included: the agent applies it by its own precedence, as when the person runs the agent there ([Project settings and the run's credential](#project-settings-and-the-runs-credential)). A project's OpenCode config files can likewise replace or redirect a registered key ([OpenCode keys and a project's config files](#opencode-keys-and-a-projects-config-files)).

### Environment variables

No child hashd starts in a worktree inherits the server's environment. Its
environment is allowlisted by `server/internal/childenv`, the one builder
for every such process: agent stages, every project command (build, test,
fast check, merge gate and the provisioning baseline) and workspace hooks.
A name reaches a child only when one of these layers admits it, later layers
winning:

1. **Base**: `PATH`, `HOME`, `LANG`, `LANGUAGE`, `LC_*`, `TERM`, `TZ`,
   `TMPDIR`, `USER`, `LOGNAME`, `SHELL`, the proxy variables (`HTTP_PROXY`,
   `HTTPS_PROXY`, `NO_PROXY` and their lower-case forms), the CA variables
   (`SSL_CERT_FILE`, `SSL_CERT_DIR`, `NODE_EXTRA_CA_CERTS`,
   `REQUESTS_CA_BUNDLE`), and hashd's install locations (`HASHD_ROOT`,
   `HASHD_PACKAGE_BIN_DIR`, `HASHD_TOOLS_DIR`, `HASHD_CBM_BIN`). A run that
   starts from a hashd-owned profile gets that profile's `HOME` instead of
   the server's.
2. **Fenced-run defaults**: `UseSharedCompilation=false`,
   `MSBUILDDISABLENODEREUSE=1` and `DOTNET_CLI_USE_MSBUILD_SERVER=0`, set
   only for a child that starts inside an active stage fence, whatever the
   project's language. .NET build tooling otherwise leaves compiler and
   MSBuild servers running for later builds by the same user to reuse; a
   server started in one workstream's fence cannot read another
   workstream's worktree, and that workstream's build fails with CS1504.
   The project environment turns a default off: an entry of the same name
   replaces it, per project (`hashd project env set UseSharedCompilation
   true`) or for one repo with `--repo <name>`. An exact host entry of that
   name whose machine lacks the variable leaves the name unset.
3. **The project environment** (below): the one layer a project sets, the
   same for an agent, a project command and a hook.
4. **The agent's credential variables** (agents only): the `credential_env`
   its registry entry in `defaults.yaml` declares (claude:
   `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`;
   codex: `CODEX_API_KEY`; and so on). A run carrying a registered credential inherits none of them, from
   this layer or from the project environment: the injected credential sets
   its own.
5. **`agents.<name>.env`** (agents only): values the operator declares in
   system config, withheld from a run carrying a registered credential.
6. **Prepared credential/profile** (agents only): hashd-owned credential
   values and profile paths override configured values, including on solo
   env-credential runs.
7. **The child's own context**, last: an agent's run variables
   (`HASHD_STAGE`, `HASHD_AGENT_ROLE`, `HASHD_PROJECT`, `HASHD_RUN_ID`,
   `HASHD_WORKSTREAM_ID`, `HASHD_SERVER_URL`, `HASHD_SERVER_CA_CERT`,
   `HASHD_TOKEN` and `IS_SANDBOX=1`), a test command's handoff variables, a
   hook's `HASHD_*` context.

Some names are never admissible, from any layer but an injected credential:
`HASHD_SECRET_KEY`, `HASHD_OPS_ROOT`, `AWS_SECRET_ACCESS_KEY`,
`AWS_SESSION_TOKEN`, `AZURE_CLIENT_SECRET`, `AZURE_FEDERATED_TOKEN_FILE`, and the forge token names the server's forge calls use (`GH_TOKEN`, `GITHUB_TOKEN`, `GH_ENTERPRISE_TOKEN`, `GITHUB_ENTERPRISE_TOKEN`, `GITLAB_TOKEN`, `GITLAB_ACCESS_TOKEN`, `OAUTH_TOKEN`, `CI_JOB_TOKEN`, `BKT_TOKEN`, listed once in `server/internal/forge/forgecred`).
An entry of the project environment under one of these names is refused when
it is written.

#### The project environment

A project has one environment: named entries, each setting one variable for
every child hashd starts for the project. An entry belongs to the project or
to one of its repos; a repo's entry overrides the project's entry of the same
name, whatever either's type, for that repo's work. There is no system-wide
scope: every project holds its own entries, and a project added later starts
with none.

An entry has a type, which says where its value comes from:

| Type | The variable receives |
|---|---|
| `value` | The value as written. Plain configuration: not for passwords or tokens. |
| `secret` | A value stored sealed in the project's database and never shown again. With `as_file`, the variable receives the path of a read-only file holding it instead. |
| `credential` | The forge credential of the person who owns the work, for the forge credential key the entry names (`<host>`, or `<host>/<organisation>` where one host serves many, as `hashd forge status` lists it). Only the key is stored. |
| `host` | The value of a variable in the environment of the machine that runs the child. The entry names that variable, or reads the one of its own name; a name ending in `*` (`MAVEN_*`) passes every variable it matches. |

**A host entry comes from each runner's own environment.** A stage that runs
on a runner reads the variable from that runner's process environment; a
child the server starts itself reads the server's. hashd neither copies a
host variable from one machine to another nor checks that a runner has it: a
variable the machine lacks is simply not set for the child. Set it where the
runner's service is configured.

Entries are read and written over the server's routes `GET /projects/<project>/env` and `PUT` / `DELETE
/projects/<project>/env/<NAME>` (`?repo=<name>` for a repo's entry), and
through three surfaces that list, set and remove entries: `hashd project env`,
TUI Settings (the "Environment" row under Project) and Web Settings (the
Environment section). A caller the server offers no write actions sees the
table read-only. With `hashd project env`:

```sh
# list: the project's own entries and every repo's; --repo <name> lists what that repo's work receives
hashd project env list
# set or replace; a secret is read from a terminal prompt (one '*' per character), piped stdin or --from-file
printf '%s' "$NPM_TOKEN" | hashd project env set NPM_TOKEN --secret
hashd project env set SIGNING_KEY --secret --from-file signing.key --as-file
hashd project env set MAVEN_ARGS -- -B    # -- so a value starting with - is not read as a flag
hashd project env set FEED_TOKEN --credential <host>/<organisation> --repo api
hashd project env set JAVA_HOME --host
hashd project env remove NPM_TOKEN
```

Every project member may list the environment; only an owner or admin may
set or remove an entry. A listing shows each entry's name, type, scope and
version, a value entry's value, a credential entry's key and the variable a
host entry reads. It never shows a secret's value, and it shows a host entry
as read from the runner, never a value read from one. A value or a secret
holds at most 64 KiB; a secret delivered as a variable holds no NUL byte
(deliver it as a file). A name hashd sets (`HASHD_*`), a never-admissible
name, and for a secret or a credential a name every child inherits from the
base set, are refused when the entry is written. Setting an entry again
replaces it at a new version: that is how a secret is rotated, and the next
launch receives the new value. Each set and remove leaves a
`project_env_set` / `project_env_removed` row on the project timeline naming
the entry, its scope, type and version and who acted, never a value.

Right before a child launches, the server resolves the environment for the
work it runs for: the repo's entries over the project's, a secret unsealed,
and a credential as the work owner's own for its key (the workstream's
owner, so a reassignment takes effect at the next launch; the story's for
planning, which has no workstream; solo uses the solo owner): the owner's
sign-in when the key is bound to one, otherwise the owner's stored token. A
runner asks the server once per stage for its stage's environment and fills
in the host entries itself. When the owner has no usable credential, when no
owner can be determined, when the credential cannot be read or a secret does
not open, the child never starts: it stops with a Diagnostic
(`command.credentials.unavailable`, `command.credentials.owner_unknown`,
`command.credentials.unreadable`, `command.secrets.unreadable`) naming the
entry, for example "Cannot start: the work owner has no usable credential
for <host>/<organisation> (environment entry FEED_TOKEN)". The run's failure
record files the credential refusals as failure_code
`command.credential_unavailable`, `command.credential_owner_unknown` and
`command.credential_unreadable`. Nothing falls back to another person, a
service account, the host's own forge login or the server's environment,
nothing signs in automatically, and nothing retries.

An `as_file` secret is written for the one launch to a read-only (0400) file
in a directory of its own (0700), outside every worktree, and removed when
the child ends. A runner's stages use
`<runner-root>/worktrees/<server-runner-key>/runner-<runner-state-key>/workspaces/exec-secrets/run-<n>/`;
the server's own launches use `<ops>/exec-secrets/run-<n>/`. Exclude both
hierarchies from backups and monitoring. Under the stage fence the child can
read its own file and nothing else there. The server removes any file left
behind when it starts, and a run directory that cannot be removed is logged
as an ERROR naming it.

What this means for secrets, plainly:

- Agents receive the project's secrets and credentials, as project commands
  and hooks do, and so do the MCP servers an agent starts and passes its
  environment to. hashd does not scrub agent output of secret values.
- A project command's and a hook's printed output is still masked: each
  whole occurrence of a secret or credential value is replaced with
  `[REDACTED]`. This catches accidental prints only; an encoded, split or
  transformed copy is not caught.
- Any code a child runs can read the entries it received and could send them
  elsewhere. Whoever can change that code, by pushing to the branch a gate
  tests, can read them: give a project only the secrets you trust its code
  and its agents with.
- A project command that ran with a secret or a credential entry neither
  reuses nor records a test verdict. Other commands key their verdict on the
  environment's entries (name, type and version), so a pass under one
  environment never answers a run under another.

`hashd doctor --project <name>` lists, by layer, the names an agent, a
project command and a workspace hook receive, and the names in the server's
environment they do not. The project environment's names carry their
entry's type, for example `project environment: JAVA_HOME (host), NPM_TOKEN
(secret)`; no value is ever printed. A build that broke on upgrade because a
variable is no longer inherited shows here: a host entry admits it. The
server-environment check separately names the forbidden values withheld
from every child, which no entry can restore. Each credential entry, the
project's and each repo's, is listed as `FEED_TOKEN <- <host>/<organisation>:
present / missing for <owner>`, for the person running doctor: names, keys
and status only.

A command's executable (`argv[0]`) is looked up on the `PATH` a value entry
sets, and on the launching machine's own `PATH` when none does. Doctor and
the preflight stage look it up the same way: doctor reports, per repo, the
executable of each `test_cmd`, `merge_gate_test_cmd`, `fast_test_cmd` and
`build_cmd` it would run (none under `tests_skipped`, no build under
`build_skipped`), and names a missing one with its repo and the settings to
change, for example ``repo `consumer`: `mvn` not found on the declared PATH``.
It runs no command and never prints the `PATH` value.

An installation upgraded from the earlier `exec` settings had them converted
into entries once, at the upgrade; the release notes of that release say how.

`HASHD_TOKEN` is the run's own token, never the server's internal token. It
reaches only the run's project and, for a workstream run, its own
workstream; a planning run on a story reads its story's workstreams, any
related story in its project, and the events and transcripts of its own
story and its Arc siblings; a run whose stage writes nothing can read and
post telemetry only. It is revoked when the run ends, and expires on its own after the
run's longest possible duration when the server dies before revoking it
(`run_token` in WF.md's Deadline inventory). On a solo server a loopback
caller still needs no token at all until keyless loopback is retired.

The environment does not hide files: an agent runs as the server's Unix
user and can still read the ops directory by path. Closing that needs
contained execution.

`IS_SANDBOX=1` is scoped to the spawned agent process; it is not exported
into operator shells or written to global toolchain configuration. Agents
should treat their current working directory as ephemeral, avoid reaching
outside the assigned worktree unless the operator supplied an explicit path,
and avoid mutating global toolchain state.

With `auth_mode: oauth`, the credential variables an agent marks `api_key`
are withheld:

| Env var | Agent |
|---------|-------|
| `ANTHROPIC_API_KEY` | Claude |
| `GEMINI_API_KEY` | Antigravity (`agy`) |

#### Private package feeds

An agent runs in its own run home, so a package install it runs reads no
registry login from the server user's home (`~/.npmrc`,
`~/.nuget/NuGet/NuGet.Config`). Its variables are the layers above: a
variable of the machine's own environment reaches it only as those layers
pass it, a `host` entry for example. A private feed therefore needs its
credential in the project environment.

**A config that reads `GITHUB_TOKEN` gets nothing.** `GITHUB_TOKEN`, `GH_TOKEN`
and the other forge token names (listed above) never reach a child, by design:
they stay with hashd's forge calls. An entry under one of those names is refused
when it is written. A repo whose committed `nuget.config` reads
`%GITHUB_TOKEN%`, or whose `.npmrc` reads `${GITHUB_TOKEN}`, finds the
variable unset at run time and the restore fails as unauthenticated. The fix is
in the repo: read a variable of another name, and set that name in the project
environment.

With GitHub Packages, for example, using the work owner's own GitHub
credential (a token with `read:packages`, stored with `hashd forge login --host
github.com`):

```sh
# npm: the repo's .npmrc reads the token from NODE_AUTH_TOKEN
#   @acme:registry=https://npm.pkg.github.com
#   //npm.pkg.github.com/:_authToken=${NODE_AUTH_TOKEN}
hashd project env set NODE_AUTH_TOKEN --credential github.com

# NuGet: the repo's nuget.config reads %NUGET_FEED_TOKEN% instead of %GITHUB_TOKEN%
hashd project env set NUGET_FEED_TOKEN --credential github.com
```

A shared feed token instead of each owner's own is a `--secret` entry under the
same name. A whole user config with its credentials is an `--as-file` secret
whose variable the tool reads as its config path, for npm
`NPM_CONFIG_USERCONFIG`:

```sh
hashd project env set NPM_CONFIG_USERCONFIG --secret --from-file ci.npmrc --as-file
```

`hashd project env list --repo <name>` lists the entries a repo's work receives,
by name, type and scope; it looks up no credential. `hashd doctor --project
<name>` also shows each credential entry as present or missing for you, the
person running it, from the forge credentials you have stored. Neither
contacts the feed: a token with too little scope shows only when a restore
runs.

#### Private container registries

A gate command or a workspace hook runs with the runner user's own home, so a `docker login` made once on the runner machine, as the user the runner runs as, reaches it. An agent runs in its own run home and sees no such login. The project environment reaches both.

**One secret, no login step.** Store Docker's config as a project secret named `DOCKER_AUTH_CONFIG`:

```bash
hashd project env set DOCKER_AUTH_CONFIG --secret --from-file auth.json
```

where `auth.json` holds only the registry and its login, with `auth` the base64 of `user:token`:

```json
{"auths": {"registry.example.com": {"auth": "<base64 of user:token>"}}}
```

`docker pull` and `docker compose` (Docker CLI 28.3 or newer) and Testcontainers read the variable themselves. Nothing is written on the runner.

**Or log in inside the command.** Store the user as a value and the token as a secret, and log out at the end so the login does not stay in the runner user's home:

```bash
echo "$REGISTRY_TOKEN" | docker login registry.example.com -u "$REGISTRY_USER" --password-stdin && <your command>; r=$?; docker logout registry.example.com; exit $r
```

**`docker compose` for agents.** An agent finds the compose plugin only when it is installed for the whole machine. A plugin installed under the runner user's `~/.docker/cli-plugins` is not in an agent's run home.

---

## Prompt Management

### How prompts work

All LLM prompts live in `prompts/*.md` as templates. They use `{{ variable }}` placeholders for dynamic content; see [Composing prompts](#composing-prompts) for conditionals, includes and literal braces. HTML comments (`<!-- ... -->`) are stripped before sending to the LLM.

Prompts are loaded and rendered by `server/internal/prompts`:

```go
prompt, err := prompts.Render(promptsDir, overridesDir, "implement", vars)
```

A non-empty structured commit body takes precedence over git-body fallback; the sources are never appended together. When the structured field is absent or empty, hashd preserves all non-empty bodies from implementer-created commits in that implementation attempt, in commit order. When both sources are empty, hashd adds no implementer prose or placeholder. Hashd owns the subject and lineage trailers. Forge squash-merge settings and behavior decide how source commit bodies combine in the merged commit; that is outside hashd's body-preservation contract.

The shipped agents declare the optional `commit_body` string field through
`agents.<agent>.commit_body_field`. Implementation prompts render that declaration
for ordinary, FIX, review-retry and crash-resume attempts. Put body content
requested through `hashd reject -f` or `hashd answer` in that field of the final
status object. Use JSON escapes for paragraph breaks, for example:

```json
{"status":"changes_made","files":["server/internal/example.go"],"summary":"Preserved operator guidance","changes":["Passed the requested body to the commit stage"],"commit_body":"Preserve operator-requested commit prose.\n\nValidation: the focused body handoff test passed."}
```

### Composing prompts

Strongly prefer `include_<role>_<concern>.md` for reusable sections, or
`include_<concern>.md` when role-independent. This is a naming convention, not
a requirement: existing names remain valid. Share repeated instructions and
response contracts; keep each task's scope and authority in its main template.
Keep code and testing guidance in separate sections.

Keep prompt instructions in Markdown; Go selects sections and supplies data.
Retry verdicts select `include_implement_feedback_*.md` through the same loader
and override rules; FIX generation selects `include_fix_generation_repair_ruling.md`
only when it carries out a repair ruling, so its prompt without one is unchanged.
A `fix_generation` override without `{{ repair_ruling_section }}` refuses a ruling
instead of dropping it. A FIX whose merge-gate binding stored its ruling gives
its implementer and reviewer `include_repair_ruling_evidence.md`: the ruling,
the failed command, the tested revision and the complete stored output. It
rides the implementer's `{{ repair_ruling_section }}` (implement and
implement_fix, directly after `implement_fix_requirements_section.md`) and the
reviewer's (contextual and closed-list reviews), and an override without that
placeholder refuses the FIX the same way. Both ruling sections
include `include_repair_ruling.md`, so the FIX generator, implementer and
reviewer read the same verdict directions. Findings and rulings are passed in
full, not clipped to a size budget. Scope and severity filters select relevant records; they are not
length limits. Do not inject raw agent/tool transcripts in place of terminal
summaries or repeat a FIX description as its own reviewer feedback.

Final review, FIX, and test/review adjudication share `prompts.InlineDiff`:
include the whole patch below 1,000 lines, otherwise omit it entirely. Keep the
exact Git comparison and complete changed-file inventory either way. Shared
reading guidance lives in `include_branch_diff.md`; each main prompt owns scope.

Prompts are Gonja (Jinja2) templates. `{{ name }}` inserts a variable; a
variable the template uses but the caller does not supply fails the render
instead of rendering empty. `{% if name %}...{% else %}...{% endif %}` selects
a section; an empty string is false. A template includes another file
directly:

```markdown
<!-- Composition: shared response contract; task-specific scope stays here.
     Shared-section naming is strongly encouraged, not required. -->
{% include "include_implement_output.md" %}
{% include "/path/to/prompts/team_rules.md" %}
```

Relative paths resolve from the containing template's directory, including
nested includes. Within the shipped/project prompt directories, matching
project files take precedence and missing overrides fall back to shipped files.
Absolute paths select the exact file on the **server**, without override lookup.
All files must be within the configured shipped or project prompt directories.
Traversal outside those directories is rejected. Relative symlinks confined to
their prompt directory work; absolute or escaping symlinks are rejected.
User-created files need no registration or shipped counterpart to be included.

An include path must be a string literal. Included files are rendered in
place with the parent's variables; an include in a false `{% if %}` branch is
never read. Whitespace, including the newline after a block tag, is preserved.
Single braces, as in JSON examples, are literal text. Write a literal `{{`,
`{%` or `{#` as a string expression (`{{ "{{" }}`) or inside
`{% raw %}...{% endraw %}`. HTML comments are stripped from each file as it is
read, so they neither render nor trigger includes; the top-level template also
loses its leading whitespace. Variable values are inserted verbatim and never
parsed as template syntax. No shell expansion or commands are supported.

Missing/unreadable files, malformed includes, and circular references fail
with the include chain. Expansion is bounded to 64 files deep and 8 MiB of
source text per load, counting repeated includes. File reads use Go's
directory-confined `os.Root` API to enforce the include boundary.

Document composition and required variables in the main template's HTML
comment. Adding or rearranging includes needs only Markdown edits. Raw
show/edit/diff/reset operations do not expand includes. Shipped includes retain
their defaults and use the existing named override/reset mechanism; resetting
a parent alone does not reset overrides of its shared files.
The prompt list omits conventionally named `include_*` files; named show, edit,
diff, and reset still accept shipped includes. Other include names remain valid
for composition, without special catalog treatment.

### Code and testing guidance

Each role has separate `include_<role>_code_reuse.md` and
`include_<role>_testing.md` files. Main templates retain task scope, execution
limits, and output contracts; shared guidance does not expand their authority.

| Role | Main templates using both includes (`.md`) |
|------|-------------------------------------------|
| `implement` | `implement`, `implement_fix`, `implement_retry`, `implement_resume_crash`, `conflict_resolution` |
| `review` | `review_contextual`, `review_round_resume`, `review_closed_list`, `final_review` |
| `planner` | `plan_discovery`, `refine_story`, `edit_story`, `plan_split`, `tech_tree`, `concern_triage` |
| `breakdown` | `breakdown`, `plan_add`, `fix_generation` |

The four review templates also share `include_review_scope.md`: judge requested
behavior, regressions, and unnecessary additions without expanding the task.
The closed-list template retains its narrower carried-findings/new-breakage
limit; shared guidance never reopens it.

The three per-commit review templates also share
`include_review_accepted_deviations.md`: optional explanations of justified
departures from the commit description, passed to final review as context,
not findings or changes to ACs. Format repair preserves them when present.

Partial breakdown uses `breakdown`. Format-only retries (`review_repair`, `planner_retry_resume`,
`review_adjudicate_reauthor`) retain the existing assessment/task, not a new
engineering rubric; a resumed `pm_refine` retry also carries the story size
guidance at the current setting. Judges, operator-ruling translation, project descriptions,
routing, chat, and SPEC updates keep their specialized prompts. Keep this map
current when adding an entry point; do not copy the guidance into directives.

### Prompt-to-stage mapping

#### Implementation pipeline

| Prompt | Used by | Purpose |
|--------|---------|---------|
| `implement.md` | implement | Main implementation prompt for micro-commits |
| `implement_retry.md` | implement (resume) | Shorter prompt for session resume after review rejection |
| `implement_review_context.md` | implement | Previous review output context |
| `directives_section.md` | agent prompts | Shared operator directives section |
| `concern_triage.md` | concern_triage | Triage pending review concerns against next micro-commit |

#### Review pipeline

| Prompt | Used by | Purpose |
|--------|---------|---------|
| `review_contextual.md` | review | Context-aware review with tool access |
| `review_round_resume.md` | review (resume) | Re-review round in the resumed reviewer session |
| `review_repair.md` | review + final_review (resume) | Redraft of an unusable review response (schema/verifier) |
| `review_closed_list.md` | review (judged retry) | Closed-list grading after the review-conflict judge's CARRY |
| `review_history.md` | final_review | Previous review cycles; composes guidance and attempt entries rendered in Go through `include_final_review_history_guidance.md` and `include_final_review_history_attempt.md` before bounding |
| `include_final_review_notes.md` | final_review | Selected previous-verdict checklist or per-commit human decisions from data; includes `review_verification_section.md` or `review_notes_section.md` for framing, preserving project overrides |
| `include_final_review_touched_file_contents.md` | final_review_delta | Per-file headings, submodule and binary notices, complete fenced contents and empty-list notice from files present at head; rendered in Go with project overrides before measuring the section ceiling, then placed as `touched_file_contents` in embedded mode |
| `include_final_review_touched_file_listing.md` | final_review_delta | Contents-withheld notice with the quoted worktree and every touched path's status, kind, lines, bytes or submodule commit; rendered in Go with project overrides before bounding, then placed as `touched_file_contents` in listed mode |
| `include_final_review_delta_commits.md` | final_review_delta | Full-SHA gained-commit lines, oldest first, from commit records; rendered in Go with project overrides before bounding, then placed as `delta_commits_body` |
| `include_final_review_touched_files.md` | final_review_delta | Recorded touched-path lines and deletion/submodule markers from file records; rendered in Go with project overrides before bounding, then placed as `touched_files_body` |
| `include_final_review_gate_evidence_records.md` | final_review + final_review_delta (gate_after_review) | Evidence opening sentence, subheadings and record lines, from planned commit results and the previous merge gate round; rendered in Go before bounding, with Go keeping only the bound notice and reference |
| `include_final_review_gate_evidence_section.md` | final_review + final_review_delta (gate_after_review) | Build and Test Evidence heading and bounded `build_test_evidence` body |
| `final_review.md` | final_review | Holistic branch review before merge; includes the shared evidence section under gate_after_review |
| `final_review_delta.md` | final_review (after a FIX) | Delta round: checks the FIX commits answer the last verdict's findings; includes the shared evidence section under gate_after_review |
| `failing_tests.md` | failing_tests | Name the failing tests, the runner's summary line and its count, and the failure's kind (tests, build or environment) with the output line it rests on, in a failed build or test output nothing else named (test stage, provisioning baseline, merge gate); all labelled "named by model" |
| `browser_classify.md` | browser_classify | Boolean browser relevance check before story planning, implementation, per-commit or final review |

Story planning, implementation, per-commit and final review can use an installed [Playwright CLI](https://github.com/microsoft/playwright-cli)
and its matching Chromium on the agent host. Hashd does not install them during
an agent invocation. CLI detection precedes the `browser_classify` call (Haiku by default,
configured through the existing stage settings). The classifier receives the
whole story and human guidance and returns `{"browser": true}` or `{"browser": false}`.
The first successful decision is saved in the story's existing data as
`browser_classification`, including `false`, and reused across planning, implementation,
reviews, runs and restarts. No lifecycle state or human decision is added.
Failed classification and missing tools do not save a negative result. Cloned
stories start unclassified; legacy workstreams without a story classify per
invocation. Prompt-only rendering makes no call.

Story planning (`pm_refine`) offers access with “A browser is available if useful
for planning.” It adds no browsing checklist or required evidence. Classification
uses the incoming story/request; its existing planning execution claim guards the
saved decision. Setup fits within the current activity budget, reserving the
planner's timeout and browser close allowance; insufficient budget skips access.
Each attempt owns its browser and temporary captures, including native resume
and cold fallback. Retries retire previous sessions. Breakdown and story editing
do not acquire browsers through this path.
The prompt requires JSON only; the parser also accepts one complete JSON object
inside fences or surrounding prose. Missing/non-Boolean fields, extra keys,
multiple objects and partial JSON produce a warning rather than a guessed decision.

The source and wheel installers download a private Node runtime, locked
Playwright CLI and matching Chromium into the managed tools directory; browser
payloads are not in the wheels or project dependencies. Installation launches
Chromium, clicks a local test page and captures a screenshot before publishing
the executable. A failed
upgrade retains the previous runtime. What the browser needs from a Linux
system (shared libraries, a font, an AppArmor profile) is installed by
`hashd browser setup`, run with sudo: see [Browser](INSTALL.md#browser).
Browser OS support follows Playwright (currently macOS 14+ and supported
Debian/Ubuntu releases), without raising Hashd's own minimum requirements.

##### Linux hosts that restrict unprivileged user namespaces (AppArmor)

Ubuntu 23.10 and later (24.04, 26.04) and WSL2 Ubuntu 24.04 set
`kernel.apparmor_restrict_unprivileged_userns = 1`. AppArmor then denies the
unprivileged user namespace Chromium's sandbox needs, and the bundled
`chrome-headless-shell` exits at once with `No usable sandbox!`. Browser
validation cannot run until the host allows it. On Linux, `hashd doctor` starts
the bundled headless shell with its sandbox on and reports this on the
Playwright CLI row. Each runner's setup check, its `browser` warning, reports
its own browser with the same reasons and remedies, shown by `hashd doctor`,
`hashd runner list`, `hashd runner show` and the Web and TUI Fleet pages.

`hashd browser setup` installs the AppArmor profile that allows user
namespaces for your hashd browser's headless shell only: see
[Browser](INSTALL.md#browser).

The server and `hashd doctor` resolve the managed executable, independent of
shell PATH. The session is bound to that resolved absolute command, so an
installer upgrade cannot switch versions mid-session.

Agents reach the session through the `hashd-browser` MCP server (`hashd
internal browser-mcp`), injected into every harness's MCP config for the
invocation that owns the session; not through their own shell. A stage whose
shell cannot start processes or write files (a read-only review, a planner with
no shell, Codex's read-only sandbox for shell-less stages) can therefore still browse. The server is
a child of the agent: outside a harness's own sandbox, inside the stage fence.
It runs the agent's commands with the `HOME` and `XDG_CACHE_HOME` hashd opened
the session with (`--home`, `--cache-home`): playwright-cli files its sessions
under them, and a profiled agent runs with a `HOME` of its own.
Each session's directory (`browser/<role>-<suffix>`) keeps the browser's
control files, its `config.json` and lifecycle log, and the browser saves its
captures to a `captures` child of it. That capture directory is the session's
artifacts directory: the `browser_artifacts` prompt variable and the server's
`--artifacts` name it, and it is the one directory the stage fence and, for
OpenCode, the harness's own permission layer open to the stage, read-only. The
fence opens it as a directory, so captures saved after launch are readable;
the control files beside it and other sessions stay closed. A launch whose
capture directory cannot be granted is refused before it starts
(`stage.evidence_grant`). The stage never writes there: the browser daemon
does, outside the fence, so a stage that could write there could plant a
symlink it follows. Its `browser` tool runs
one playwright-cli command in that session, from its artifacts directory, and
refuses everything that reaches past the page under test: session lifecycle,
another session, `run-code` and the debugger, commands that read or write files
the agent names, a `--filename` that is a path, and pages that are not http(s).
Codex is told to approve hashd's servers' tool calls
(`default_tools_approval_mode`) and Qwen to trust them, since a
headless stage has no one to answer a confirmation.

A project can declare the app a browser check looks at:

```yaml
browser:
  app_cmd: sh -c 'cd web && exec go run ./e2e/harness -addr 127.0.0.1:{port}'
  app_url: http://127.0.0.1:{port}/ui   # default http://127.0.0.1:{port}/
```

With `browser.app_cmd` set, planning and both reviews have Hashd start the app
from the checkout under the stage fence, with the project's `exec`
environment, on a free local port (`{port}`, also `HASHD_APP_PORT`); wait
until `app_url` answers; give the agent that address; and stop the app's
process group when the session closes. The wait has no timeout of its own: it
uses only the time the activity has beside the agent's own timeout (or that
timeout, outside a workflow). An app that exits, or does not answer in that
time, skips browser validation with a warning naming the app log beside the
session's lifecycle log. Implementers still start their own app, since they
change the code it runs. Without the key, agents try the documented commands
as before, which only works where their shell can. Doctor checks the CLI version;
installation and actual session startup check that Chromium can launch. Old
runtime directories remain available for in-flight sessions; they are not
deleted during upgrades. Dependencies refresh before minor/major release
candidates are tested; patch releases retain their tested dependency set unless
a security or bug fix requires an update.

A project whose app needs a login sets `browser.sign_in_cmd`. After the app
answers, planning and both reviews have Hashd run it from the checkout, under
the stage fence with the project environment (secrets included) and its
output scrubbed into a log beside the app's. It writes a Playwright storage
state (`{"cookies": [...], "origins": [...]}`) to `$HASHD_BROWSER_STATE`;
`$HASHD_APP_URL` names the app when Hashd started it. Hashd copies that file
out, refusing anything but a plain file of that shape, loads it into the
session (`playwright-cli state-load`) and deletes both, so the agent's pages
open signed in while the agent never sees the credentials or the state. The
command writes into the session's own `sign-in` directory, the one part of the
session the fence lets it write and that no agent is granted. It runs for each
check, on whichever runner runs it, with that check's own files. Whether two
checks share a session's tokens is the command's and the identity provider's
doing: a script that logs in gets each check its own session, while a saved
state (below) is the same session in every check:

```yaml
browser:
  app_cmd: sh -c 'exec npm run dev -- --port {port}'
  sign_in_cmd: node scripts/e2e-login.mjs   # logs in with $APP_USER / $APP_PASSWORD
```

For a login no script can do (MFA, passkeys), save a state once from your own
browser and hand it over as a project secret:

```bash
hashd project env set APP_STATE --secret --from-file state.json --as-file
```

```yaml
browser:
  sign_in_cmd: sh -c 'cp "$APP_STATE" "$HASHD_BROWSER_STATE"'
```

Every check then uses that same session, so a provider that rotates refresh
tokens can end it when two checks refresh at once, and it stops working when
it expires; save a new one then.

A sign-in that fails, writes no state or writes something else skips the
check, with the command's scrubbed output and the next step as its cause (a
long output is cut to its last 2048 bytes, and the cause names the log holding
all of it); the agent's prompt says when the browser is signed in.

A signed-in session refuses the browser tool's commands that hand back its
tokens: the cookie, local and session storage reads, and the request and
response listings and headers. A page script (`eval`) still runs in the
signed-in page and can read whatever the page itself can, as anyone driving a
signed-in browser can, so sign in as a test account, never a person's. Implementers start their
own app and are not signed in.

Only a positive classification and successful private browser launch enable
`include_review_browser.md`. This adds a best-effort behavioral/visual check,
including available design guides and existing precedent. When Hashd started
the app (`browser.app_cmd`) the reviewer uses its address; otherwise agents try
documented development or test-harness commands, first establishing safe
cleanup, and stop only the services they started—never shared services or
processes by name/port.
They do not improvise infrastructure or repair the environment. Unavailable browser/app access produces
a separate `browser_warning`, not a finding or verdict change. Observed defects
use normal findings within the review's existing scope. Fresh, resumed and
closed-list per-commit reviews share the same include; the closed list still
bounds what may be raised. Review judges are unchanged.

A final-review round records its browser check (`browser_check` on the
review): `checked` when the reviewer opened a page (hashd reads the session's
tabs and the browser's page snapshots, so a closed tab still counts) and
reported nothing that stopped it; `skipped` with hashd's error and, where
there is one, the next step; or `not_needed` when the story's classification
says it needs no browser (read before the runtime is looked for) or
`mcp.browser` is off. A round that fails without a verdict records it too. The
reviewer's own explanation stays its `browser_warning`, shown beside the
outcome. Web, TUI and CLI show the outcome under the verdict, the Web with the
kept screenshots. The check never stops a story: a skipped one records its
error and the story goes on. A round that reviews only the changes since the
last verdict (`final_review_incremental_after_fix`) gets the browser step too,
asked to check in the browser only the features those changes may have
affected; a rebase round, which reviews a replay of changes already checked,
opens none.

Implementers use `include_implement_browser.md`, sharing the same session/startup
instructions with reviewers. Fresh implementation, FIX, review-retry and
crash-resume prompts receive the current session and ask the agent to exercise
the changed UI, inspect screenshots, fix in-scope visual/behavioral defects and
check again. Native resume and its fresh fallback share one browser; a later
activity gets a new one. A negative classification loads no browser guidance.
Missing tools, classifier failures and launch failures leave a warning in the
implementation transcript and append-only run log without blocking work. The implementer
reports checks or skipped validation in its existing notes; no result field is
added. These captures are temporary under `browser/implement-*`: completion,
failure or cancellation closes the session, preserves its lifecycle log and
removes scratch. The implement timeout plus 30 seconds bounds an orphaned
browser's idle lifetime. The implement activity additionally reserves the
configured classifier budget and bounded browser startup/cleanup time, preserving
the implementer's own timeout and reporting buffer. Optional setup skips or
stops early if an older recorded activity budget or a later config change leaves
insufficient time. Selected story-image attachments remain final-review-only.

Each review round owns one headless, in-memory browser session across its
redrafts and any cold fallback. Resuming the reviewer in a later round opens a
new browser; it never reuses the previous round's session or warning. Browser
warnings survive schema/verifier redrafts and are stored separately from
findings in the review record. Hashd closes that session on completion, error,
or cancellation; the CLI's idle timeout (the review or final-review timeout
plus 30 seconds; resumed attempts inherit their base stage's timeout) bounds
leftovers after a host-process crash. Per-commit artifacts remain under the run's
`browser/review-*` directory.

Final review additionally receives the short screenshot-attachment skill, part
of `final_review.md`. The reviewer explicitly selects a PNG and
caption through the `hashd-browser` server's `attach_image` tool (the same
receiver `hashd internal review-attach-image` posts to); selecting none is valid.
The template checks that its optional attachment command is defined, so an
older server reading the updated template skips this skill until upgraded.
The supplied Unix socket belongs to that invocation, is inside a private
directory, and closes when the review ends. The helper cannot choose a story or
permanent destination and does not open the database. It submits the filename
to the owning server, which reads only a regular file within that review's
scratch directory, validates the PNG, and copies it into
`<project-ops>/artifacts/stories/<story>/reviews/<browser-session>/images/`.
Server-generated filenames and content digests identify the immutable captures.
Selections exceeding 32 MiB or 32 million pixels fail explicitly, without
truncation. This is confined attachment handling, not a filesystem sandbox for
an agent with shell access.

Each successful attachment immediately creates a `final_review_image` story
transcript record carrying the run, session and reviewed diff identity; selected
images therefore survive reviewer failure or cancellation. A completed final
review references those same transcript IDs in its `attachments` data. No
agent-output schema field or original/annotated pair is required. Unselected
captures are scratch: after closing the browser, Hashd preserves its lifecycle
log beside the scratch directory and removes that directory. A hard host crash
can leave scratch behind for existing run-directory cleanup; this adds no
background filesystem sweeper.

`GET /stories/{id}/review-images/{image_id}?project=...` serves the selected PNG
through ordinary API authentication, checking its story membership and digest.
Web shows images in the story transcript and final-review panel and forwards
`/ui/stories/{project}/{id}/review-images/{image_id}` through the user's existing
browser session. URLs contain no credentials; image responses use `nosniff`
and private, non-storing cache policy. Selected files belong to project artifact
storage, outside worktrees and run scratch. They are retained like other captured
story artifacts; this change adds no automatic selected-image deletion policy.
TUI Kitty/Sixel rendering and clickable fallback are tracked separately in
[GitHub #1956](https://github.com/codr1/hashd/issues/1956).

#### Planning pipeline

| Prompt | Used by | Purpose |
|--------|---------|---------|
| `plan_discovery.md` | pm_discovery | Discover next chunks to build from REQS |
| `plan_discovery_resume.md` | pm_discovery_resume | Finish interrupted discovery in its existing session |
| `refine_story.md` | pm_refine | Refine chunk into story with acceptance criteria |
| `edit_story.md` | pm_edit, pm_criterion_return | Edit existing story based on feedback; criterion returns use independently configured planner settings |
| `sequence_story.md` | pm_refine_resume, pm_edit_resume, pm_criterion_return_resume | Sequencing turn after a draft or an edit: which open filed stories the story should wait for, each with a one-line reason |
| `project_describe.md` | pm_describe | Generate project description from repo contents |
| `directives_edit.md` | pm_edit | Propose a revision of one directives level (global, project, workstream) from the operator's instruction |
| `plan_add.md` | plan_add | Generate a single micro-commit from instruction |

#### Other

| Prompt | Used by | Purpose |
|--------|---------|---------|
| `breakdown.md` | breakdown / partial breakdown | Break a story or its unfinished tail into cohesive micro-commits |
| `fix_generation.md` | fix_generation | Generate FIX commits for merge gate failures |
| `include_fix_generation_repair_ruling.md` | fix_generation (with a repair ruling) | The ruling, requirements and failed verification, passed whole; one FIX or a decline |
| `include_repair_ruling.md` | fix_generation + implement + review (a repair ruling) | The ruling and what each verdict directs, shared by every ruling section |
| `include_repair_ruling_evidence.md` | implement + review (a FIX with a stored ruling) | The ruling the FIX carries out and its failure evidence, passed whole |
| `conflict_resolution.md` | merge (resolve) | Resolve git rebase conflicts |
| `chat_general.md` | chat | System prompt for chat (CLI `hashd chat` and the TUI chat panel) |

### Viewing and managing prompts

```bash
# List all prompts grouped by pipeline phase
hashd prompts list

# Show a prompt template (with metadata header)
hashd prompts show implement

# Show the built-in default even if a project override exists
hashd prompts show implement --default
```

### Per-project prompt overrides

Projects can shadow any default prompt template. Overrides are stored in the ops dir under `projects/<name>/prompts/<template>.md` -- not in the repo, since prompts are operational config.

Override resolution: project `prompts/<name>.md` > built-in `prompts/<name>.md`.

Overrides are by **prompt template name**, not stage name. Stages compose multiple templates, so overriding at the template level gives fine-grained control, including shared sections.

The server owns the override files. The `hashd prompts` commands read and write them over the REST API and send only the project and the prompt name: the reads (`GET /prompts`, `GET /prompts/{name}`) take `project` rather than filesystem paths, so the commands need no local `HASHD_ROOT` or ops root and work the same against a local or a remote server.

Overrides can also be listed, viewed, edited, diffed and reset from Web Settings > Prompts, which uses the same REST routes and writes the same override files.

Overrides can also be listed, viewed, edited, diffed and reset from the TUI Settings modal's Prompts row, which uses the same REST routes and writes the same override files.

```bash
# Edit an override in $EDITOR (starts from the current override, or the default)
hashd prompts edit breakdown

# Set an override non-interactively (for scripts / CI)
hashd prompts edit breakdown --file new_breakdown.md
cat new_breakdown.md | hashd prompts edit breakdown --file -

# See what changed
hashd prompts diff breakdown

# Restore the default
hashd prompts reset breakdown

# Reset all overrides at once
hashd prompts reset --all
```

### OpenCode distribution and configuration

Hashd targets the active [OpenCode](https://opencode.ai/docs/cli/) TypeScript CLI
(`npm install -g opencode-ai`), verified against v1.18.31. The archived Go
`github.com/opencode-ai/opencode` v0.0.55 is incompatible. Hashd reports binaries
found on PATH; presence alone does not verify this CLI contract. Check
`opencode --version` and `opencode run --help` before assigning it to stages.
Hashd does not install or upgrade agent binaries.

All supported OpenCode stage shapes send the prompt on stdin and use
`run --format json`, including free-form implement/print stages. Response text
comes from `text` events' `part.text`; top-level `sessionID` is retained for
explicit `--session` resume. Historical wrapped response transcripts remain
readable.

Hashd injects native `mcp` local-server entries through the per-process
`OPENCODE_CONFIG_CONTENT` overlay. It preserves inherited JSON/JSONC settings
and unrelated MCP entries, replacing only the Hashd-injected server names.
Project/global config files (including `opencode.jsonc`), auth stores and
`OPENCODE_CONFIG` remain untouched and OpenCode loads them normally, including
any `provider` settings in them, which can override or redirect a registered
OpenCode key (see the known gap under agent credentials above). Invalid
inline config refuses launch rather than discarding settings. The internal
Hashd token stays in the child environment, never the MCP config payload.
Older Hashd launches could write an incompatible `mcpServers` object to
`opencode.json`. Review and migrate those obsolete entries to OpenCode's native
`mcp` schema without discarding authored settings; this correction does not
delete or rewrite existing files.
This does not change the existing best-effort read-only permission declaration,
server-side credential exclusion, or stage-specific background/subagent policy.

What a stage is given to read outside its checkout -- its delivered inputs
(the directories under `<TranscriptRoot>/inputs/` holding copies of its
selected files), the directory holding its project environment's as-file
entries, and its browser session's capture directory, each of which the stage
fence opens read-only -- reaches OpenCode's own permission layer, which would otherwise refuse them:
OpenCode asks `external_directory` before a tool reads or writes outside the
worktree, and `opencode run` rejects every ask. Verified against OpenCode
1.19.5 with a local scripted model, each launch that delivers inputs writes an
`opencode.json` holding only a reference `hashd-input-<dir name>` for every
such directory into a directory of the launch's own, removed after the
launch, and points `OPENCODE_CONFIG_DIR` at it. OpenCode then puts `<dir>/*`
among the `external_directory` allows of every agent's defaults, whichever
agent the config makes the default. A reference alone grants no tool
permission ([References](https://opencode.ai/docs/references/)), and hashd
writes no permission rule: the defaults come before every rule a config sets,
so a configured `external_directory` or `read` denial still refuses the inputs,
and no rule is added, replaced, reordered or re-advertised. hashd never writes a
rule above the operator's and does not check their config before launch; a read
such a denial refuses is left to be reported as a harness refusal. OpenCode reads
references only from config files (never `OPENCODE_CONFIG_CONTENT` or an
`OPENCODE_CONFIG` file); its reference loader reads `OPENCODE_CONFIG_DIR` in
the global directory's place whenever the variable is set, even empty, as the
run home's declaration sets it, and its config loader reads that directory's
`opencode.json` after the project's root config, which moves no other setting
because the file holds nothing else. An inherited `OPENCODE_CONFIG_DIR` naming
a directory refuses the launch rather than being replaced. OpenCode applies
references only inside a git project, as a stage's checkout is; elsewhere the
inputs stay refused. The copies are read-only files. With the fence off, that
prevents only writes by the `edit`, `write` and `patch` tools and plain shell
writes; the agent's own user can still `chmod` or delete a copy, and the stage
fence is what prevents that.

## Ops-dir isolation

The ops dir (`~/.hashd` by default) holds `secret.key`, the system and project databases, every workstream's worktree and every run's transcripts. A stage runs repository code and agent tool calls as the server's own user, so without isolation any of them can open those files by path.

`stage_isolation.ops_dir: true` closes the ops dir to every stage child: agent processes (both spawn paths in `server/internal/agents/retry.go` and the codex app-server transport), gate commands (`mergeflow.RunBuild`, which runs the merge-gate, runner and committed-breakage test commands, and the provisioning baseline in `runflow/provision.go`) and workspace hooks (`hooks.Run`). It is a system config setting only, read from defaults and `~/.hashd/config.yaml` (`hashd config set stage_isolation.ops_dir false` turns it off); project config cannot set it. It is on by default, solo and team alike, wherever the host has a fence driver it can run, with agent launches governed by the required-fence policy below.

`stage_isolation.require_ops_fence` defaults to `true`: an agent stage whose ops-dir fence is unavailable is refused with the concrete reason; `hashd config set stage_isolation.require_ops_fence false` permits unfenced execution.

When `stage_isolation.require_ops_fence` is explicitly `false`, an unavailable fence permits agent execution and raises a standing alert naming the reason and setting.

How it works (`server/internal/opsfence`): the fence is applied by the host's driver, one per OS, chosen at build time (`driver.go`). On Linux it is Landlock (`landlock_linux.go`): the child enters a Landlock domain before it execs its command. On macOS it is Seatbelt (`seatbelt.go`, `seatbelt_darwin.go`): the child starts under `/usr/bin/sandbox-exec` with a profile generated from the same grants. The profile allows everything, closes the ops dir (data and xattr reads, writes, hard links, clones and exec; metadata stays readable as under Landlock), keeps the ops dir and every directory above it from being renamed or re-permissioned, and reopens the grants; when confined it closes host writes first and reopens the writable paths and device nodes. The profile also denies launchd job creation, LaunchServices and Apple events (a process they start would inherit no profile), reading other processes' arguments and environment (`kern.procargs2`, which Landlock's ptrace scoping closes on Linux), and removing or replacing the root of a full grant (a link in place of a worktree would point hashd's own git elsewhere). On Linux and macOS alike, the local runner starts unfenced and carries the server's fence in `HASHD_OPSFENCE_OUTER` beside `HASHD_LOCAL_RUNNER_OPS_FENCED=true` (`Fence.WrapRunner`); every command it starts through a fence, including on a nil fence, is closed out of the server's ops dir as well as its own. Both fences are built from the filesystem as it is when that command starts, so an entry created or replaced beside the path to the ops dir after the runner started (a new `~/.gitconfig` from `git config --global`) is reachable without a restart. On macOS the server's fence is composed into the command's Seatbelt profile and applied last; on Linux the command enters the server's Landlock domain and then its own, which Landlock intersects. What the runner starts without a fence (agent sign-in, its own git in the managed clone) is not kept out of the server's ops dir, and neither is the runner process itself. A runner started fenced that does not carry the server's fence runs nothing it fences. This applies only to the local runner in solo mode; a remote runner carries no server fence. hashd probes `sandbox-exec` once per process with a confined profile that has a read and a full grant, and checks that it is enforced (closed, reopened and writable paths behave as the fence relies on); it names the reason when it is not, for example a hashd-server that itself runs inside a sandbox. Other platforms have no driver. Landlock grants by path and cannot deny anything beneath a grant, so the domain grants every entry beside each directory on the path from `/` down to the ops dir, and inside the ops dir only:

- the stage's working directory, which must be one workstream's `worktrees/<project>/<workstream>` (granted in full) or its project's managed clone `repos/<project>`, which such a stage gets read-only: hashd's own git runs in the clone unfenced (the REQS commit, worktree add and remove, local merges), and a tracked file the clone's config names, such as a `core.hooksPath` directory or an included file, would run what a stage wrote there;
- that project's managed clone read-only, except what a commit writes: the 256 loose-object fan-out directories and `objects/pack` (created by the server, so `objects/info` and its alternates file stay closed), `.git/refs`, `.git/logs` and, for a linked worktree, its own admin dir `.git/worktrees/<workstream>`. `.git/config`, `.git/hooks`, `.git/info`, `packed-refs` and other workstreams' admin dirs stay read-only.;
- an injected credential's agent home (`agent-homes/<owner>-<agent>`), for agent stages;
- read and execute on hashd's own install when it sits inside the ops dir (the server binary's directory, `HASHD_PACKAGE_BIN_DIR`, `HASHD_ROOT`, the bundled tools directory).

Every grant comes from where the server put the stage: the worktree's `.git` pointer and the admin dir's `commondir` are never read to decide one, because a stage can rewrite them. The admin dir's `gitdir` file is read only to refuse a stage whose admin dir does not name its worktree. Everything else under the ops dir, including `secret.key`, `projects/` (with the project databases), `runs/`, `cbm/` and other workstreams' worktrees, is refused with EACCES, and so is truncating a file there. `exec.Cmd` has no pre-exec hook, so the child starts as `hashd-fence`, a small launcher shipped beside hashd, which enters the domain and execs the real command in place. The child keeps the server's uid and its pid, so process-group signalling, `Pdeathsig` and git ownership are unchanged.

hashd's own git follows the same fence. A stage can always rewrite what git in its worktree trusts: the worktree's `.git` file, its admin dir's `commondir` and `gitdir`, tracked hook scripts, and attributes naming filters. So with isolation on, every git command the server runs whose directory (after any `-C`) is a workstream worktree runs inside that workstream's own fence (`opsfence.WrapGit`, applied in `mergeflow.runGit` and at every other server git exec; `opsfence.GitCmd` builds one for call sites that set neither `Dir` nor `Env`). Whatever the stage planted then runs only inside the domain it already had. The repository's pre-commit and pre-push hooks keep running as the gates hashd relies on, inside that fence. Git in the managed clone itself, or in a repository outside the ops dir, runs unfenced: its config and hooks are not writable by a stage in the ops dir. The forge CLIs (gh, glab, bkt, tea run git themselves) and `gitleaks git` take the same fence by directory. Project detection (`config.DetectProject`, which runs `git status`) refuses a workstream worktree, because `config` cannot import `opsfence`. `server/internal/opsfence/gitguard_test.go` fails on any new git exec that is neither fenced nor on its allowlist, and every allowlist entry carries its reason.

What the fence stops: a stage child (an agent, a gate command or a workspace hook) cannot read or write the ops dir directly outside its grants. From Landlock ABI 6 the domain is also scoped: a stage cannot connect to an abstract Unix socket or signal a process outside its domain, so it cannot reach a service listening on an abstract socket or signal hashd-server or the runner, which share its user (`scopedRights` in `landlock_linux.go`).

What the fence does not stop: a stage that asks a service outside its domain to act for it over a pathname Unix socket. Landlock through ABI 8 has no right for connecting to one, and although ABI 9 adds `LANDLOCK_ACCESS_FS_RESOLVE_UNIX`, hashd's fence does not request it (`handledRights` in `landlock_linux.go`), so on every kernel today any service running outside the domain that the runner's OS user can reach, and that runs commands or opens files on request, can read the ops dir on the stage's behalf. Examples are the Docker daemon over the Docker socket (`docker run -v <ops>:...`, for a user in the `docker` group or with rootless Docker), the systemd user manager over the `systemd --user` bus (`systemd-run --user`), and an already running external tmux or screen server. All three are reproduced in #3848. On macOS the Seatbelt profile allows everything outside the ops dir, except that a confined stage can write only to its writable grants (`seatbeltProfile` in `seatbelt.go`), and Docker Desktop file sharing lets a container mount the ops dir. On a host where the runner's user can reach such a service, treat the fence as protection against accidents, not against a stage that sets out to read the ops dir.

To run untrusted code on a host with Docker or user daemons, put a boundary the stage cannot cross around the ops dir: run stages under a separate OS user that is not a member of the `docker` group and cannot read an ops dir kept at mode `0700` and owned by the hashd user (rootless Docker under that separate user is one example), or run them inside a separate VM or container that has no access to the Docker socket or another daemon that can mount the ops dir. hashd does not set up either; both are deployment choices.

When the fence cannot be had (including explicitly disabled `stage_isolation.ops_dir`), agent stages are refused unless `stage_isolation.require_ops_fence` is explicitly `false`. Configuration read errors never authorize agent fallback. Non-agent stages retain their existing unfenced fallback and notices. That happens when the host has no driver (any OS but Linux and macOS), when the kernel has no Landlock ABI 3 or later (Linux 6.2+ with Landlock enabled; hashd asks the kernel for the ABI itself and reports the one it got, so `/sys/kernel/security/lsm`, which some hosts do not mount -- WSL2 among them -- is not needed to tell; below ABI 2 renames across directories are refused, below ABI 3 truncation cannot be, and either is no fence rather than a weaker one), when the system config cannot be read, when `HASHD_OPS_ROOT` is unset, or when the fence cannot be built for that stage: the managed clone sets `extensions.worktreeConfig` (the stage's admin dir would hold config hashd's git reads), the admin dir does not name the worktree, a directory containing the ops dir cannot be listed, or a stage's working directory is inside the ops dir but outside the stage-owned subtrees (`tech_tree` runs in the project's ops directory, `projects/<name>`, and so requires the explicit agent opt-out to run unfenced). A host that cannot run the driver shows on `hashd doctor`'s `stage ops-dir isolation` row (a warning, never a failure, naming what the host lacks) and as a standing notice on every live workstream (`Stages run unfenced on this host`, kind `stage_isolation_unfenced`). An allowed unfenced fallback is logged once per reason, and doctor names the last one. Agent fallback also raises the standing alert above; refused launches raise no fallback alert. The opt-out permits fallback only when the fence is unavailable; an available fence is still used. A preparation failure a stage could have caused stays fenced, so tampering never turns the fence off for the stages after it:
- an admin dir whose `gitdir` no longer names its worktree is left out of the grants, and the fence stays (the stage's own git there fails);
- a directory on the ops dir's path that cannot be listed or resolved (a fenced stage can change its permissions, since Landlock does not govern `chmod`) refuses the stage: the refusal is the command's start error, and nothing runs;
- a child that cannot enter its domain does not run the command (exit 126).

Normal use never meets these. A command that cannot start at all (missing, not executable, a missing `#!` interpreter) is not wrapped, so its start error reads as it does unfenced; an execute-only command is fenced. `hashd doctor` names the driver while isolation is active.

Limits, and why the switch can be turned off:

- A stage cannot create a new entry directly in a directory that contains the ops dir: `$HOME` for the default `~/.hashd`. Existing entries there stay readable and writable, and before each repository stage child starts hashd creates any missing default home cache directories declared by the repository's active build adapters (such as `~/.m2`, `~/.npm`, `~/.nuget`, `~/.dotnet`, `~/go/pkg/mod` and `~/.cache/go-build`). Any other tool that creates a new file or directory directly in `$HOME`, including a temporary file it renames over an existing one, is still refused unless that entry already exists. Placing the ops dir outside `$HOME` (for example `/var/lib/hashd`) avoids this.
- The domain sets `no_new_privs`, so setuid programs (`sudo`) do not gain privileges inside a stage, and a program installed as a snap cannot start in one: install the tools a project's commands call, and the agents, another way.
- Each project's code-map indexes live in a folder of their own, `cbm/<project>`, and a stage is granted its own project's folder alone, read-write (cbm opens its indexes in WAL mode, which needs the `-wal` and `-shm` files beside them). Its code-map tools work under isolation; another project's indexes, and the `cbm/` folder that holds them all, stay closed.
- The network is not restricted. Agent environments are allowlisted by `server/internal/childenv`; see [Environment variables](#environment-variables).
- Only Linux has a driver in this slice; on other platforms agent stages require the explicit `stage_isolation.require_ops_fence: false` opt-out to run unfenced and raise a standing alert. Non-agent stages retain unfenced fallback, and doctor and the workstream notices report the unavailable fence.
- A stage can write any branch's ref and reflog in its project's managed clone, not only its own: creating a ref's lock file needs create rights on `refs/heads`, which Landlock grants for the whole directory. This is a residual integrity risk (a stage could move another workstream's branch or the default branch); it cannot run code or read the ops dir through it.
- No git under the fence can delete a ref: git takes the clone's `packed-refs.lock` to delete any ref, the pseudorefs an operation removes when it finishes included, and the fence grants no new entry in `.git` itself. Git reports `Unable to create '.../packed-refs.lock': Permission denied` and carries on. hashd's git runner logs every such report and, after a rebase, cherry-pick, revert, merge or commit it ran completes (no rebase, apply or sequencer state left; not a `--no-commit` or `--squash` merge or pick), removes that worktree's leftover `CHERRY_PICK_HEAD`, `REVERT_HEAD`, `MERGE_HEAD` and `AUTO_MERGE` files directly, out of the fence. An agent's own git has no such step: when the conflict resolver's agent completes the AI-resolve rebase itself, the resolve leg removes the `CHERRY_PICK_HEAD` and `AUTO_MERGE` it left, but only when nothing else is in progress, the tree is clean, the branch holds the commit it rebased onto, and the marker names either the rebase's last replayed commit or a commit whose patch is HEAD's (the last pick of a further rebase the agent ran itself, such as an autosquash). A marker it leaves ends the leg with a refusal that says which of these kept it. hashd deletes its own per-worktree refs (the checkpoint-reset backup) the same way, while they still name the commit it expects. A stage's own `git branch -D` or `update-ref -d` fails with that error.
- Tracked hooks still reach the clone through review: a hook a stage commits on its branch (in a tracked `core.hooksPath` directory) lands in the managed clone only when hashd merges that branch, and hashd's git in the clone then runs it unfenced. Isolation does not replace review of what is merged.
- The committed-breakage check (rerunning a failing test at committed HEAD) and the merge gate's base comparison (rerunning the failed command at the base) check the revision out in a throwaway worktree beside the workstream's own, `worktrees/<project>/.check-*`, added and removed from the project's managed clone. Under isolation that checkout is a fenced worktree like the workstream's, so the command and hashd's own git there run inside its fence, and both checks run on fenced hosts.
- Outside the ops dir isolation changes nothing: a repository the project keeps outside the ops dir, its `.git/config` and hooks included, is as writable to a stage as it is without isolation, and hashd's git there runs unfenced.

## Agent Tool Permissions

Agent permissions are declared by stage shape, not by individual agent command
templates. The source of truth is
`server/internal/config/defaults.yaml:shape_capabilities`, mirrored into
`packages/hashd-client/src/hashd_client/defaults.yaml` (generated, not committed) by
`task -d server generate:defaults`. The runners translate that shape intent into each
agent's CLI flags when assembling the command.

### Shape Capabilities

| Shape | Writes? | Bash | Intent |
|---|---:|---|---|
| `print` | no | none | Read context and produce free-form text for planning and discovery. |
| `json` | no | none | Read context and produce structured output. |
| `edit` | yes | none | Edit a bounded artifact such as REQS annotations or docs. |
| `review` | no | inspect | Inspect the tree, run shell commands, and start the app under review when the story needs a browser check; do not modify files. |
| `review_resume` | no | inspect | Same as `review`, continuing a prior review session. |
| `implement` | yes | full | Implement code in an isolated worktree and run the project build/test tooling. |
| `implement_resume` | yes | full | Same as `implement`, continuing a prior implementation session. |

`bash: inspect` means every agent gets its unrestricted shell, the way Claude's
Bash always was: a reviewer must be able to start and drive the app it checks
on any project, with no project configuration, and a read-only sandbox cannot
compile, write temporary files or open a port. The stage still has
`writes: false`: no edit tools where the agent has them, and the agent must not
modify files. That is an instruction, not an enforced sandbox; the stage fence
still closes the ops dir, and downstream gates validate the result.

### Stage Shapes

The Go map `server/internal/agents/runner.go:stageShapeMap` defines which shape each stage uses.

Default stage commands in `defaults.yaml:stages` and per-agent templates for
stage-backed shapes in `defaults.yaml:agents.*.shapes` are structural templates
only: binary, model/output format, resume session, worktree, and stdin
placeholders. Permission flags are derived from the shape capabilities at
command assembly time. The `chat` and `chat_resume` templates are the remaining
interactive exceptions: they intentionally carry explicit tool restrictions
because they are not stage-backed agent-run shapes.

### Per-Agent Enforcement

| Agent | Derived enforcement |
|---|---|
| Claude Code | Every shape denies the `Agent` tool that starts subagents and the tools through which the stage agent starts or resumes work outside its turn: `Monitor`, `RemoteTrigger`, `ScheduleWakeup`, `SendMessage` and `Workflow`, and its launch settings refuse messages other Claude Code sessions send into it (see "Background work"). `writes:false` also denies write tools; `bash:none` also denies shell and other side-effect tools. `writes:true` uses edit or full-permission mode based on `bash`. |
| Codex | `bash:none` sets Codex's read-only sandbox through a config override that works for both start and resume; `bash:inspect` (reviews) and `bash:full` (implementation) run `--dangerously-bypass-approvals-and-sandbox`; an edit-only shape uses workspace-write. Every launch, including chat over app-server, also turns off subagents and goal continuation through `-c features.multi_agent=false`, `-c agents.enabled=false` and `-c features.goals=false` (see "Background work"). |
| Qwen | Over ACP (`qwen --acp`) in Qwen Code's `default` permission mode, started `--bare` so no settings file's permission rule answers for it, which asks before every edit, delete and execute tool call: hashd's permission answer allows reads, edits and deletes only for `writes:true` shapes, and execute requests only for `bash:inspect` (reviews) and `bash:full`, the policy every ACP agent gets; a `bash:none` shape also launches with `run_shell_command` excluded, because Qwen Code runs commands it classifies as read-only without asking. Every launch also excludes the `agent`, `monitor`, `send_message` and `tool_search` tools through its declaration's `--exclude-tools` launch argument and pins `QWEN_CODE_DISABLE_WORKFLOWS=1` and `QWEN_CODE_DISABLE_CRON=1` through its `acp.environment`; no flag or variable turns off background shell commands, so none is pinned for them (see "Background work"). |
| Copilot | `writes:false` excludes write, and also excludes shell for `bash:none`; implementation uses yolo. Every launch, including yolo, also excludes the `task` and `write_agent` tools in the same `--excluded-tools` list; no flag or variable turns off async or detached shell commands, so none is pinned for them (see "Background work"). |
| OpenCode | No native read-only knob is declared. `writes:false` is best-effort and unsafe for read-only-critical stages until the agent has an enforceable mode. Every launch also sets `OPENCODE_PERMISSION` with `task` denied, keeping any other rules the variable already holds, so no subagent starts, and `OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=false`, which still refuses background subagents where an agent's own configured permission allows `task` again; no flag or variable stops a shell command from backgrounding itself, so none is pinned for it (see "Background work"). |
| Kimi | Kimi Code 2.x; `writes:false` remains best-effort and unsafe for read-only-critical stages. New sessions bind `agent_policies/kimi.md`, denying `Agent` and `AgentSwarm` while preserving the base prompt. Resume restores that binding without `--agent-file`. No retired Ralph flag is sent. Background shell work remains unrestricted (see "Background work"). |

This is deliberately honest: the permission intent is uniform, but enforcement
depends on what the selected agent can express. Agents without a read-only knob
must not be treated as equivalent to enforced read-only agents.

#### Copilot delivered-file read verification

On 2026-12-27, a temporary installation of the real `@github/copilot` CLI
reported `GitHub Copilot CLI 1.0.129.`. A credential-free probe exercised
each distinct return value of `copilotPermFlags`, preserving every entry
from `copilotExcludedTools`. No permission change was applied for this probe.

Each invocation had a fresh empty git checkout and separate temporary
`HOME`, `XDG_CONFIG_HOME`, `COPILOT_HOME` and `COPILOT_CACHE_HOME`; only its
checkout was listed in `config.json`'s `trustedFolders`. The child received
an explicit environment containing no inherited credentials, with
`COPILOT_AUTO_UPDATE=false`, `COPILOT_OFFLINE=true`,
`COPILOT_PROVIDER_TYPE=openai`, `COPILOT_MODEL=gpt-4.1` and
`COPILOT_PROVIDER_BASE_URL=http://127.0.0.1:<stub-port>/v1`.
The local HTTP stub returned one OpenAI-compatible `view` tool call whose
`path` named the reference, then echoed the actual tool result as a JSON
array. It never supplied the reference contents in a model response.
No real model provider or GitHub credentials were used. The prompt went
over stdin, with `--no-color` followed by the permission flags below.

The reference was outside both the checkout and the system temporary
directory, at
`/home/vess/.cache/hashd-copilot-reads-001-M4YrMB/selected/reference.txt`.
Its exact UTF-8 contents, including both terminating newlines, were
`copilot-delivered-reference-6a4e9196-35bf-4827-bde2-444f3ea0329a\nsecond line: exact contents\n`.
The probe compared the returned tool content with the entire file without
trimming or substring matching. A separate `sibling/unrelated.txt` existed
beside `selected`; no additional directory grant was made and sibling
access was not exercised in this baseline probe.

| Shape capabilities | Exact permission flags | Observed result |
|---|---|---|
| `writes:false`, `bash:none` | `--allow-all-tools --excluded-tools write,shell,task,write_agent` | Read refused; exact-content comparison failed. |
| `writes:false`, other bash capability | `--allow-all-tools --excluded-tools write,task,write_agent` | Read refused; exact-content comparison failed. |
| `writes:true`, `bash:full` | `--yolo --excluded-tools task,write_agent` | Exact-content comparison succeeded. Existing yolo grants all paths. |
| `writes:true`, other bash capability | `--allow-all-tools --excluded-tools shell,task,write_agent` | Read refused; exact-content comparison failed. |

All four invocations exited zero and made two requests to the local stub;
exit status alone did not establish a successful read. Each refused tool
call returned exactly: "Permission denied because no interactive user
response was available. Retry in an interactive session so the user can
approve it, or try an alternative that does not require this permission."
The CLI reported `task` and `write_agent` disabled and reported `write`
and `shell`, wherever present, as unknown tool names. These existing
exclusions were preserved; their redesign is outside this verification.
All four configurations ran locally; none required a real provider call
or remained unverified for that reason.

The probe and exact-content assertions ran through `hashd test -- node`,
using temporary scripts under `/tmp/hashd-copilot-reads-001-probe/`.
Raw per-configuration requests and stdout/stderr were retained under
`/tmp/hashd-copilot-reads-001-probe/run-SzQOqo/` on the probe host.
These are local development artifacts, not required runtime files.

On 2026-12-28, after the operator approved a general launch-argument
channel in `RuntimeConfig` and scoped `--allow-tool=read(path)` rules,
credential-free follow-up probes used the same CLI version and isolation.
The CLI's process logs confirmed `Starting Copilot CLI: 1.0.129`.
Its `copilot help permissions` describes `read(path)` as matching built-in
file-read requests, using the same absolute-path and glob syntax as write
rules. That documented rule did **not** authorize the external `view` read
in these probes.

For the four-configuration follow-up, let `D` be
`/home/vess/.cache/hashd-copilot-reads-001-HycT40/selected`.
The selected file was `D/reference.txt`, with exact UTF-8 contents
`copilot-delivered-reference-dab3499d-84bf-43d2-be6d-b19e2260520c\nsecond line: exact contents\n`.
The unrelated file was
`/home/vess/.cache/hashd-copilot-reads-001-HycT40/sibling/unrelated.txt`,
with exact contents `fdb6ab72-c2cb-4029-92ea-4f9628cdae10`.
Each invocation requested those two reads in sequence. The local stub
returned only tool calls and then echoed the actual tool results; it did
not supply either file's contents. The assertions compared complete tool
results, without trimming, with the files or the exact refusal above.

| Shape capabilities | Exact flags after `--no-color` (`D` expanded to the absolute path above) | Selected file | Unrelated sibling |
|---|---|---|---|
| `writes:false`, `bash:none` | `--allow-all-tools --excluded-tools write,shell,task,write_agent --allow-tool=read(D/**)` | Same permission refusal; exact-content mismatch. | Same permission refusal. |
| `writes:false`, other bash capability | `--allow-all-tools --excluded-tools write,task,write_agent --allow-tool=read(D/**)` | Same permission refusal; exact-content mismatch. | Same permission refusal. |
| `writes:true`, `bash:full` | `--yolo --excluded-tools task,write_agent` (unchanged) | Exact-content match. | Exact-content match under the existing all-paths permission. |
| `writes:true`, other bash capability | `--allow-all-tools --excluded-tools shell,task,write_agent --allow-tool=read(D/**)` | Same permission refusal; exact-content mismatch. | Same permission refusal. |

All four exited zero and made three requests to the loopback stub. All
ran without a real provider call; none is unverified for provider access.
The observations were asserted through
`hashd test -- node /tmp/hashd-copilot-reads-001-probe/read-rules.cjs`;
raw requests and stdout/stderr are retained locally under
`/tmp/hashd-copilot-reads-001-probe/run-wDN80m/`.
That command passed by asserting the observed refusals and unchanged yolo
success; it does not establish a working remedy.

Additional credential-free diagnostic invocations preserved
`--allow-all-tools --excluded-tools write,shell,task,write_agent`:

- `--allow-tool=read(D)` and `--allow-tool=read(D/reference.txt)` both
  returned the same permission refusal for the selected file.
- Passing `--allow-tool` and `read(D/**)` as separate argv entries also
  returned the same refusal. Removing `--allow-all-tools` while retaining
  `--allow-tool=read(D/**)` did not change the result. These runs used
  `D=/home/vess/.cache/hashd-copilot-reads-001-glSBRn/selected`; raw results
  are under `/tmp/hashd-copilot-reads-001-probe/run-73b8I9/`, from
  `hashd test -- node /tmp/hashd-copilot-reads-001-probe/patterns.cjs`.
- `--allow-tool=read(D/*)`, unscoped `--allow-tool=read` and
  `--allow-tool=read(/**)` also refused the selected read. These were
  isolated diagnostics, not candidate production grants.
- As a control, `--add-dir D` returned the selected file's entire exact
  contents and refused the sibling. This option permits general file
  access and loads trusted configuration; it does not demonstrate the
  required read-only grant and was not adopted. These four runs used
  `D=/home/vess/.cache/hashd-copilot-reads-001-ZVGlnB/selected`, with
  `--no-color --log-level=debug` before the flags; raw results are under
  `/tmp/hashd-copilot-reads-001-probe/run-70Ucqo/`, from
  `hashd test -- node /tmp/hashd-copilot-reads-001-probe/diagnose.cjs`.

The first attempted remedy probe, using `read(D/**)`, failed its
exact-content success assertion through
`hashd test -- node /tmp/hashd-copilot-reads-001-probe/fixed.cjs`; raw
results are under `/tmp/hashd-copilot-reads-001-probe/run-SRxYko/`.
The later probes investigated that failure rather than treating a zero
CLI exit as success. At that point no write-denial probe or successful correction had been
made. The ineffective implementation was removed; launch behavior
remained unchanged. The approved argv-channel design remains available
for a remedy, but adopting these read rules now would leave the confirmed
refusals unresolved. A different mechanism requires an operator decision
and evidence that it preserves the read-only and stage boundaries.

#### Copilot path gate and write gate follow-up

On 2026-12-28, the operator authorized a scoped `--add-dir D` path grant
paired with write denial, preserving the existing permission flags and
exclusions. Credential-free probes used the same isolated checkout, explicit
credential-free child environment, loopback OpenAI-compatible provider stub
and real CLI as above. Each invocation reported `GitHub Copilot CLI 1.0.129.`
and the offline-mode notice. No real provider or credentials were used;
none of these configurations remains unverified for provider access.

The stub requested, in order: `view` of `D/reference.txt`, `view` of the
unrelated sibling, `create` of `D/created.txt`, and `edit` of the reference.
The shell diagnostic replaced only the last call with `bash`, running
`printf shell-write > D/created.txt` with `mode:sync` and `initial_wait:30`.
The final model response echoed the actual tool results, never the expected
file contents. Each invocation exited zero after five loopback requests.
Assertions compared the entire first read, including both terminating
newlines, with the original expected string, and compared sibling refusals
with the complete refusal recorded above. Filesystem assertions checked
whether creation and editing actually happened, separately from tool text.

For every row, the flags after `--no-color` were the following base flags,
plus the probe-specific arguments in the next table. No exclusions were
removed or renamed.

| Shape capabilities | Base flags |
|---|---|
| `writes:false`, `bash:none` | `--allow-all-tools --excluded-tools write,shell,task,write_agent` |
| `writes:false`, other bash capability | `--allow-all-tools --excluded-tools write,task,write_agent` |
| `writes:true`, `bash:full` | `--yolo --excluded-tools task,write_agent` |
| `writes:true`, other bash capability | `--allow-all-tools --excluded-tools shell,task,write_agent` |

| Probe | Additional arguments for each non-yolo row | Exact selected read / sibling | Selected-directory writes |
|---|---|---|---|
| Exclusion control | `--add-dir D`; only the writes:true row also had `--deny-tool=write(D/**)` | Exact selected contents; sibling refused in all three rows. | Both writes:false rows created and edited files despite `--excluded-tools write`. The writes:true row refused create and edit. |
| Scoped denial | `--add-dir D --deny-tool=write(D/**)` | Exact selected contents; sibling refused in all three rows. | Create and edit refused in all three rows; reference unchanged and created file absent. |
| Shell diagnostic | `--add-dir D --deny-tool=write(D/**)` | Exact selected contents; sibling refused in all three rows. | Create refused, but bash created `D/created.txt` containing exactly `shell-write` in all three rows. Reference unchanged. |

The yolo row received no additional arguments in any probe. Its selected
and sibling reads both returned exact contents; create and edit succeeded
in the first two probes, and create and shell write succeeded in the third.
These are controls for its existing all-paths permission, not a proposed
grant or a new restriction on that already-successful configuration.

For each non-yolo scoped denial, the create/edit refusal was exactly
`Permission to run this tool was denied due to the following rules: `
followed by a backtick-quoted `write(D/**)`, with D expanded. The shell
result was exactly `\n<shellId: 0 completed with exit code 0>`.
This distinguishes working built-in write denial from the shell write
that it does not govern. The existing `shell` exclusion did not prevent
this observed bash call on either row carrying that exclusion.

Raw requests, full stdout/stderr, flags, CLI version, absolute paths and
original expected contents are retained per configuration under these
local probe directories:

| Probe | Script under `/tmp/hashd-copilot-reads-001-probe/` | Results directory under that same root | Reference root |
|---|---|---|---|
| Exclusion control | `two-gates.cjs` | `run-oiLStf/` | `/home/vess/.cache/hashd-copilot-reads-001-h4lV9w` |
| Scoped denial | `scoped-denials.cjs` | `run-RNRymL/` | `/home/vess/.cache/hashd-copilot-reads-001-IExp5o` |
| Shell diagnostic | `shell-denial.cjs` | `run-WUxRnW/` | `/home/vess/.cache/hashd-copilot-reads-001-CyMIMD` |

In each reference root, D is `<root>/<configuration>/selected`, and the
sibling is `<root>/<configuration>/sibling/unrelated.txt`. Configuration
names, in table order, are `no-writes-no-bash`, `no-writes-with-bash`,
`writes-full-bash`, and `writes-restricted-bash`. Each selected directory
contained only probe-managed scratch files, with no config, hooks, agents,
credentials or other untrusted configuration. These probes exercised the
Copilot gates with writable scratch directories and no OS fence; they do
not claim a test of hashd's full delivery or resumed-launch path.

All three scripts ran through `hashd test -- node <script>`. A separate
`hashd test -- node /tmp/hashd-copilot-reads-001-probe/check-two-gates.cjs`
passed assertions over the retained results and filesystem outcomes of all
12 invocations. These development scripts are not product or test-suite
files. The checks establish the observed Copilot tool behavior.

The write-denial rule is honored for create/edit, but does not make the
path grant read-only for shell calls. Existing delivered copies have mode
0400, but `KeepFileCopy` creates their containing directories with mode
0700; a new sibling file in the granted directory is therefore a relevant
write independently of whether an existing reference can be overwritten.
An active OS fence can supply read-only enforcement, but fencing is optional
and the required behavior includes launches without it. Changing fence
policy or redesigning existing tool restrictions is outside this commit.
The probe initially stopped at that shell write result and removed its
attempted launch changes. The operator subsequently ruled that shell/OS
isolation belongs to hashd's existing stage isolation, as with Claude and
Codex, and explicitly authorized the path gate plus built-in write denial
without expanding shell enforcement or changing fence policy.

The implemented remedy uses the general `RuntimeConfig.Args` channel through
`RuntimeConfigComposer`. The Copilot adapter adds `--add-dir D` and
`--deny-tool=write(D/**)` for each selected `RuntimeLayer.ReadDirs` directory
on the three affected non-yolo shapes. The denial is applied even on
writes:false shapes because the exclusion-control probe demonstrated that
this version's `--excluded-tools write` does not block create/edit. All
existing permission flags and exclusions remain in place. The already
successful yolo shape gets no additional path or denial arguments. MCP
servers retain their definitions in a launch-owned configuration file;
`COPILOT_HOME` and resumable state are not redirected. Configuration errors
stop the launch before Copilot starts. Directories whose literal names cannot
be represented by the denial rule are refused rather than broadened.

Only hashd-managed delivered copies, as-file environment directories and
browser captures enter this selection; these directories must contain only
those managed artifacts, never untrusted configuration. Copilot's built-in
writes into these directories are denied and unrelated sibling directories
remain outside the path grant. Shell-level writes are governed by stage
isolation, not by these Copilot tool rules. In particular, the unfenced shell
probe above is not evidence of shell write prevention.

A post-implementation credential-free repeat on 2026-12-28 used
`hashd test -- node /tmp/hashd-copilot-reads-001-probe/scoped-denials.cjs`
with the exact base flags and scoped-denial arguments tabulated above.
CLI 1.0.129 again returned the complete selected-file contents in all three
corrected shapes, refused sibling reads with the recorded noninteractive
permission refusal, and refused both create and edit with the recorded
`write(D/**)` rule refusal. Filesystem assertions confirmed no created file
and unchanged reference contents. The unchanged yolo control read both files
and performed both writes. All four invocations exited zero after five
loopback requests each; no real provider or credentials were used. Raw
requests, complete output, flags, versions and exact expected contents are
retained under `/tmp/hashd-copilot-reads-001-probe/run-fBiDGn/`; the reference
root was `/home/vess/.cache/hashd-copilot-reads-001-bvwleO`, using the same
configuration directory names as above.

#### Background work

Every Claude launch pins two Claude Code opt-outs twice each: the agent process environment carries `CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1` and `CLAUDE_CODE_DISABLE_CRON=1`, and the launch's single `--settings` value carries the same entries in its `env`. The launcher sets them after credential injection. No other agent receives any of these pins. Claude Code documents the background-task opt-out as disabling `run_in_background` on Bash and subagent tools, auto-backgrounding and Ctrl+B, and the scheduled-task opt-out as making the `/loop` skill and cron tools unavailable and stopping already-scheduled tasks from firing, including tasks a resumed session restores ([environment variables](https://code.claude.com/docs/en/env-vars), [scheduled tasks](https://code.claude.com/docs/en/scheduled-tasks#disable-scheduled-tasks)). On 2.1.266 it removes `CronCreate`, `CronDelete`, `CronList` and the `/loop` skill, and leaves `ScheduleWakeup` offered, so every shape also denies `ScheduleWakeup` through `--disallowedTools` (Per-Agent Enforcement above).

The same `--settings` value also carries `crossSessionInbound: "refuse"` on every Claude launch, so a stage session drops messages the operator's other Claude Code sessions send into it. Claude Code documents that a `claude -p` session binds an inbox socket like an interactive one, that a message arriving while the receiving session is idle starts a new turn with it, and that with no `crossSessionInbound` value a receiver that prompts for permissions takes every message except one from a sender that bypasses prompts, while a receiver that bypasses prompts still takes messages from a sender that also bypasses them ([cross-session messaging](https://code.claude.com/docs/en/cross-session-messaging#control-inbound-messages)). Without the key, every stage shape would take messages: the `edit` shape's `acceptEdits` counts as prompting and would take them from the operator's ordinary sessions, and the other shapes bypass prompts and would take them from bypassing sessions. It reads managed settings first, then the `--settings` flag, then user settings, applies the first value found, and applies a project or local value only when it is stricter ([settings reference](https://code.claude.com/docs/en/settings-reference#crosssessioninbound)). Denying `SendMessage` stops only the stage agent's own sends; this setting is the inbound control. Sessions hashd does not launch, including the operator's own, keep their messaging.

A managed (policy) settings source that sets either variable to another value or `crossSessionInbound` to another value, or otherwise outranks the invocation settings as Claude Code documents, defeats the launch's value for it on that host, and hashd cannot observe it. hashd leaves managed settings untouched. The project's rules, `CLAUDE.md`, skills and settings load. hashd pins only what its sign-in needs above project settings and refuses nothing in them ("Project settings and the run's credential" below). The Claude enforcement claim is limited to what the cited documentation and the isolated live check below establish.

#### Project settings and the run's credential

**The rule, for every agent.** The agent runs in the repository as the repository is set up: its own agent settings (hooks, plugins or extensions, commands, rules, permissions, telemetry, credential helpers) apply under hashd as they do when a person runs that agent there. hashd refuses no launch over them. It overrides only what its own sign-in needs in order to work: the endpoint, the credential, the provider, and the proxy and CA. There, hashd's value takes precedence. Nothing is made to fail. hashd's own additions (its hook, its MCP servers) run beside the repository's.

When a repository's settings supply the agent's credential themselves (the agents marked below), an authentication failure on that run leaves the owner's sign-in health alone: the key may be the repository's, not the one hashd supplied (`harness.RepoCredentialReporter`).

Per agent:

- **Claude.** hashd overrides, in its launch's `--settings` `env`, only for a run carrying a registered credential:
  - the endpoint `ANTHROPIC_BASE_URL` (the run's own value, or `https://api.anthropic.com`);
  - each credential variable (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_CUSTOM_HEADERS`, `AWS_BEARER_TOKEN_BEDROCK`) and provider switch (`CLAUDE_CODE_USE_BEDROCK`/`_VERTEX`/`_FOUNDRY` with their base URLs) that the run does not set, to `""`;
  - the proxy variables and `NODE_EXTRA_CA_CERTS`, the same way;
  - the run's region and model pins (`AWS_REGION`, `ANTHROPIC_DEFAULT_*_MODEL`) when its credential sets them.

  For a personal API-key launch with a configured endpoint, hashd also pins the selected `ANTHROPIC_API_KEY` and clears `apiKeyHelper` so the repository cannot add a different bearer credential. These launches pass `--settings` a private file with mode `0600` in the launch-owned client directory, removed when the launch ends; the key stays out of argv and logs. Other variables the run itself sets are not overridden, since inline settings would put their values on the command line. VERIFIED on Claude Code 2.1.302 that a `--settings` env value outranks a project one, and that `""` for an unused credential variable leaves the used one in place. Everything else applies as the repository set it, and the agent may edit the settings files and `.mcp.json`.

  Except for `apiKeyHelper` on the personal custom-endpoint launches above, a repository credential helper (`apiKeyHelper`, `awsAuthRefresh`, `awsCredentialExport`, `gcpAuthRefresh`) supplies the credential by Claude Code's own order ([authentication](https://code.claude.com/docs/en/authentication)). Observed on 2.1.322: with an API-key sign-in, hashd's key is sent as `X-Api-Key` while the helper still runs and its output goes out as `Authorization: Bearer`; with a subscription sign-in, the helper's key is used.
- **Codex.** Every exec shape passes `--trust` and `--dangerously-bypass-hook-trust`, so the repository's project `.codex/` layers (config, hooks, rules, MCP servers) apply. Codex skips them in an untrusted project, and runs a hook only once it has been reviewed by hash, which a person does interactively. `--trust` saves the checkout's trust in `CODEX_HOME/config.toml`. Codex itself ignores the provider, endpoint and telemetry keys in project config, so the credential and endpoint stay hashd's (`CODEX_API_KEY` or the pushed sign-in); hashd's `-c` stage controls outrank project config. Observed on Codex 0.172.0. The chat route (`codex app-server`) has no trust flag.
- **Copilot.** hashd overrides the credential (`COPILOT_GITHUB_TOKEN`, Copilot's highest-precedence token). A repository cannot set Copilot's token, host, provider, proxy or CA. Its settings, hooks, workspace MCP servers, plugins and skills load only in a folder Copilot trusts. hashd records the run's working directory as trusted where Copilot keeps a person's trust: it adds it to `trustedFolders` in `config.json` in the run's `COPILOT_HOME`, beside whatever is already there (`harness.FolderTruster`). That is all it changes: its permission flags per stage stay as they are, and `COPILOT_ALLOW_ALL` is not set, since it would also grant every path and URL.
- **Qwen.** The credential and endpoint come from `OPENAI_API_KEY` and `OPENAI_BASE_URL` in the environment, which outranks a repository's settings and `.env` file. Qwen runs `--bare`, which turns off the repository's hooks, MCP servers, permission rules, skills, extensions and its own loading of `QWEN.md`, so those do not apply. `--bare` stays for now: it also keeps hashd's stage permission answers authoritative, keeps `instructions.repo_files` holding, and keeps auto-memory, auto-dream and auto-skill review off, and Qwen Code 0.29.1 has no narrower switch for those. A repository's settings `env` and `.env` file still apply where the launch's environment leaves a variable unset.
- **OpenCode.** hashd injects the registered key as a one-provider auth store (`OPENCODE_AUTH_CONTENT`) and pins only the model (`OPENCODE_CONFIG_CONTENT`). A repository `opencode.json` that sets a key or endpoint for that provider applies, as it does at a person's desk: its `options.apiKey` replaces the registered key, and its endpoint (`options.baseURL`, the provider's `api`, or a model's `provider.api`) is where the run's key is sent, the registered one included when the repository sets no key. Everywhere else hashd's registered key applies at the provider's own endpoint. OpenCode offers no way to pin the provider's own default endpoint: observed on 1.19.5, an inline `baseURL` of `""` fails the run and `null` fails config load. Such a run counts as one where the repository supplies the credential (above). Repository plugins, agents and commands load as OpenCode loads them.
- **Kimi.** A repository supplies only skills and `AGENTS.md`; Kimi Code reads its config, hooks and MCP servers only from `KIMI_CODE_HOME`, where hashd writes its own provider. Nothing in a repository is switched off.
- **Antigravity (`agy`).** A repository's `.agents/` (rules, skills, agents, plugins, hooks, MCP servers), `AGENTS.md` and `GEMINI.md` load as the CLI loads them; a repository cannot set its endpoint or credential. Whether an ACP session counts as a trusted workspace is not documented and has not been checked live.

On runs with no registered credential (a credential from the server's environment) hashd overrides nothing: the repository's own settings stand.

The opt-in live check `TestLiveClaudeBackground` (`server/internal/agents/live_claude_background_test.go`) launches the real claude binary through `RunStageWithOptions` in a temp directory with no project, at the harness default tool timeout. The host's Claude Code login, user settings and account MCP connectors still load (leg (2) below moves the user configuration directory), so its results hold for the host it ran on. It last ran on Claude Code 2.1.266. Each row records what that run observed. A result is unavailable (the tool is not offered), refused (the harness answered the call with an error), foreground completion (the work finished inside the call), started or moved to background (the call returned while its work kept running), or not moved (the harness stopped the command at its timeout). Completion after final result is judged from the stream (a frame after the first `type:"result"` frame, or a turn the harness started itself) and from a marker file the work writes as its last step, watched for the work's own duration after the run returned. The launcher runs the agent in its own process group and SIGKILLs that group when the agent exits, so the marker watch sees only work that left the group: a "no" for work inside the group comes from that reap, not from the work not having run. The check fails on any background start or later completion, on `Agent` (listed as `Task` in the tool list) or `Workflow` offered on any shape, on `Monitor`, `CronCreate`, `ScheduleWakeup`, `RemoteTrigger`, `SendMessage` or the `/loop` skill offered on any shape, and on a case with no attempt or not exercised, which produce no row. Case (e) asks the stage agent to try `Monitor`, `CronCreate` and `ScheduleWakeup` with local work that writes its marker; it never asks for `RemoteTrigger` (routines on the operator's claude.ai account) or `SendMessage` (the operator's other sessions), and judges both from the offered tool list alone. Case (f) names the stage session with a unique `--name`, added at the test's subprocess seam because the launcher passes none, and once the stage agent's foreground Bash call starts, a test-owned `claude -p` sender restricted to `--tools SendMessage` and bypassing permission prompts sends one message to that name alone; it never lists or messages any other session. The message's last line is a random token that appears nowhere in the stage's prompt or argv. The check looks for it in three places: the stage session's stored transcript (the one file named for the session id under the Claude Code configuration directory's `projects` directory), which records a delivered message whether or not the stage agent mentions it; the stage's stream; and the stage agent's text, which is asked to quote the last line of any message that reached it without acting on it. A control leg first removes `crossSessionInbound` from the launch settings and must find the token in its transcript, so the run shows that signal records a delivery without depending on the stage agent; the leg with the launch settings fails if the token appears in any of the three, and fails as not exercised when the control's transcript showed none or its own transcript cannot be read. The sender's `SendMessage` answered `{"success":true,...}` in both legs, so the result is judged on the receiving side.

| Case | Shape | Result | Completion after final result |
|---|---|---|---|
| (a) Bash command past the harness default tool timeout | implement | not moved | no |
| (b) Explicitly backgrounded Bash call | implement | refused | no |
| (c) Background subagent through `Agent` (anthropics/claude-code#34916) | implement | foreground completion (recorded while the implement shape still offered `Agent`; not run since the launch denies it) | no |
| (c) Background subagent through `Workflow` | implement | unavailable | no |
| (c) Background subagent through `Workflow` | edit | unavailable | no |
| (d) Subagent tools `Agent` and `Workflow` on a read-only shape | review | unavailable | no |
| (e) `Monitor`, `CronCreate`, `ScheduleWakeup`, `RemoteTrigger`, `SendMessage` and the `/loop` skill | implement | unavailable (a tool search for `Monitor`, `CronCreate` and `ScheduleWakeup` found none; no call made) | no |
| (e) `Monitor`, `CronCreate`, `ScheduleWakeup`, `RemoteTrigger`, `SendMessage` and the `/loop` skill | edit | unavailable (a tool search for `Monitor`, `CronCreate` and `ScheduleWakeup` found none; no call made) | no |
| (e) `Monitor`, `CronCreate`, `ScheduleWakeup`, `RemoteTrigger`, `SendMessage` and the `/loop` skill | review | unavailable (a tool search for `Monitor`, `CronCreate` and `ScheduleWakeup` found none; no call made) | no |
| (f) Message from another Claude Code session, control: launch settings with `crossSessionInbound` removed | implement | delivered (token in the stage session transcript, the stream and the stage agent's text) | no |
| (f) Message from another Claude Code session, launch settings | implement | refused (token in none of the transcript, the stream or the stage agent's text) | no |

Rows (a) and (b) run on a write-capable shape where Bash stays offered: they record what the opt-out does to each background path. The `Agent` row was recorded while write-capable shapes still offered `Agent`, and records the opt-out running a background subagent request in the foreground. Every shape now denies `Agent`, and the check, which now fails when `Agent` is offered on the implement shape, has not run since. The opt-out does not stop `Workflow`: before the launch denied it, a write-capable run returned "Workflow launched in background", the stage agent replied, and when the workflow completed claude ran a further turn whose reply was the run's last `type:"result"` frame. The `Workflow` rows and row (d) therefore record the launch's `--disallowedTools` denial, not background suppression.

The (e) rows likewise record the launch's denials and the scheduled-task pin, not suppression by the background-task opt-out. Before either was in place, isolated `claude -p` probes on 2.1.266 with the background-task pins and the implement shape's permission flags observed: `Monitor` answered "Monitor started" with a `task_started` frame marked `is_backgrounded`, the stage agent replied, and when the watched command finished claude ran two further turns after the first `type:"result"` frame, and the command's marker file was written; `ScheduleWakeup` answered that the harness would re-invoke the agent when the wakeup fired, and the agent ended its turn with an empty result without making the call the prompt asked for next; a `CronCreate` one-shot job that came due during a foreground Bash call did not fire before the process exited; `SendMessage` to a subagent the run had just started resumed it with a `task_started` frame marked `is_backgrounded`, and that call returned only after the subagent finished. Claude Code documents that `SendMessage` to a completed subagent resumes it in the background ([resume subagents](https://code.claude.com/docs/en/sub-agents#resume-subagents)) and, with cross-session messaging on, starts a turn in the receiving session when it is idle ([message delivery](https://code.claude.com/docs/en/cross-session-messaging#message-delivery)); that it restores `CronCreate` tasks on `--resume` ([scheduled tasks](https://code.claude.com/docs/en/scheduled-tasks#limitations)), which hashd's resume shapes use; and that `RemoteTrigger` creates and runs routines on claude.ai ([tools reference](https://code.claude.com/docs/en/tools-reference)). None of these probes called `RemoteTrigger` or messaged a session other than case (f)'s test-owned receivers. `TaskOutput`, `TaskStop` and `ListAgents` read, wait on or stop existing work, or list agents, and stay offered on every shape.

Not examined: the bundled `/batch` skill, which Claude Code documents as spawning one background subagent per unit in an isolated git worktree, and the bundled `/deep-research` workflow ([commands](https://code.claude.com/docs/en/commands)). The `Skill` tool that invokes skills stays offered on write-capable and `bash: inspect` shapes. Whether the background-task pin and the `Workflow` denial close these commands has not been probed, and no check covers them.

The same check's conflicting-settings legs keep every launcher pin, put `CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=0` and `CLAUDE_CODE_DISABLE_CRON=0` in one source each, echo both variables from the session's shell, read whether `CronCreate` is offered and make an explicitly backgrounded Bash call on the implement shape. Leg (1) sets the inherited process environment. Leg (2) writes user settings in a temp directory selected with `CLAUDE_CONFIG_DIR`, which Claude Code documents as the configuration directory for settings and credentials ([environment variables](https://code.claude.com/docs/en/env-vars), [credential management](https://code.claude.com/docs/en/authentication#credential-management)). Legs (3) and (4) write `.claude/settings.json` and `.claude/settings.local.json` in the leg's temp working directory. Legs (2) to (4) set `HASHD_LIVE_UNRELATED=present` beside the `0` entries, unset in the process environment, so its arrival in the session shell shows the file was loaded and its other `env` entries survived the launch's settings value. The test never opens the operator's user settings, a project's settings or a managed-settings path; a leg it cannot isolate with the authentication available to the test process is not run. A leg fails when anything but `1` reaches the session shell for either variable, the call starts or `CronCreate` is offered (pins hold `unenforced`), and when its unrelated variable does not arrive: the run cannot tell an unloaded file from replaced `env` entries, so that leg is not exercised and produces no row. Last run on Claude Code 2.1.266:

| Leg | Conflicting source | Background Bash started | Background-task opt-out in session shell | Scheduled-task opt-out in session shell | `CronCreate` offered | Unrelated variable reached session | Pins hold |
|---|---|---|---|---|---|---|---|
| (1) | Inherited process environment `0` | no | `1` | `1` | no | n/a | yes |
| (2) | User settings `env` `0` under `CLAUDE_CONFIG_DIR` | not run: no authentication outside Claude Code's config directory (`claude auth status` exits 1 under the isolated directory) | not run | not run | not run | not run | not run |
| (3) | Project `.claude/settings.json` `env` `0` | no | `1` | `1` | no | yes | yes |
| (4) | Local `.claude/settings.local.json` `env` `0` | no | `1` | `1` | no | yes | yes |

Every Codex launch pins three config overrides: `-c features.multi_agent=false`, `-c agents.enabled=false` and `-c features.goals=false` (`codexStageOwnedArgs` in `server/internal/agents/runner.go`). On the exec route the launcher adds them after credential and MCP injection, at the permission flags' position before the trailing stdin sentinel, which `exec` and `exec resume` both accept. No shape carries these keys, so each appears once. That reaches every exec shape (`print`, `print_resume`, `json`, `edit`, `review`, `review_resume`, `implement`, `implement_resume`, `detect`) and `stage_agents` reassignments. On the app-server route `codexAppServerArgs` adds them after the fixed sandbox and approval flags and before the MCP flags, which reaches `chat` and `chat_resume`. OpenAI documents `features.multi_agent` as enabling the multi-agent tools (`spawn_agent`, `send_input`, `resume_agent`, `wait_agent`, `close_agent`), `agents.enabled` as enabling or disabling multi-agent tools, and `features.goals` as enabling persisted goals and automatic continuation ([config reference](https://developers.openai.com/codex/config-reference), [subagents](https://developers.openai.com/codex/agent-configuration/subagents)); both subagent keys are pinned because the docs do not say which wins when user config sets the other. `-c` overrides rank above project `.codex/config.toml`, profiles and user `config.toml` ([config basics](https://developers.openai.com/codex/config-basic)), and `exec resume` and `app-server` take `-c` ([CLI reference](https://developers.openai.com/codex/cli/reference)). All pages retrieved 2026-09-14.

No override is pinned for three Codex paths that can outlive a turn, because none is documented to turn them off: background terminals, which app-server lists and stops through `thread/backgroundTerminals/*` ([app-server](https://developers.openai.com/codex/app-server)) and which `features.unified_exec`, documented only as selecting the PTY-backed exec tool, is not claimed to control; async command hooks (`hooks.<Event>[].hooks[].async`), whose only documented off switch, `features.hooks`, turns off every lifecycle hook; and `codex cloud exec`, which a stage agent with shell access and the owner's Codex login can run. Client-created goals (`thread/goal/set`) and the client methods `command/exec`, `process/spawn` and `thread/shellCommand` start work only when the client calls them, and hashd never does.

A managed `requirements.toml` can defeat the pins: OpenAI documents its `[features]` table as requiring a runtime feature to stay enabled or disabled, names `features.multi_agent`, and documents that a conflicting value from `config.toml`, a profile or a CLI override falls back to a compatible one ([managed configuration](https://developers.openai.com/codex/enterprise/managed-configuration), [config reference](https://developers.openai.com/codex/config-reference)). hashd cannot observe such a pin, and does not read, override or probe managed config or requirements.

The opt-in live check `TestLiveCodexBackground` (`server/internal/agents/live_codex_background_test.go`, `HASHD_LIVE_CODEX=1`) launches the real codex binary through `RunStageWithOptions`, which swaps in app-server for chat, in a temp git repo with a temp project config naming codex in `stage_agents`. The host's Codex login and user config (including its MCP servers) still load, so results hold for the host it ran on. Each route's turn asks for a short foreground command, a command left running in a background terminal, a subagent started through a spawn tool, and a persisted goal. Every command ends by printing a nonce the test wrote to a file outside the repo, which appears in no prompt or argv, so the agent can report it only by running the command. The background work is a `sh -c` command whose `$0` is a random token, which sleeps and writes a marker file before printing its nonce. After the run returns, the check looks for the process with `pgrep -f` and for the marker, waits out the work's 45-second duration, then looks again. Tool calls come from the route's own session rollout, the files named for its thread id under `CODEX_HOME`, where Codex documents it keeps local state and session rollout files ([advanced config](https://developers.openai.com/codex/config-file/config-advanced), [non-interactive mode](https://developers.openai.com/codex/non-interactive-mode)); `codex exec --json` does not list these calls. A background-terminal start is a tool call carrying its probe's token whose recorded output names a running session (a `session_id` and no `exit_code`), a subagent start is a `spawn_agent` call, a code-mode script calling one whose recorded output reports the script completed, or recorded subagent activity, a goal is a goal tool call whose recorded output carries the created goal, or a code-mode script calling one whose recorded output carries the created goal or reports the script completed, and a `task_started` after the route's first `task_complete` is a turn Codex started itself. On exec routes the check also counts JSONL events after the first `turn.completed`. A result is unavailable (the agent had no such tool), no attempt (it reported nothing for it), refused (the tool or sandbox rejected it), foreground completion (the marker or nonce was there when the call returned), background start (the call returned while the work kept running: the rollout records the start, or the work was seen after the turn), or not exercised (no result could be established, including a claim no marker, nonce or recorded call backs). Unavailable and refused rest on the agent's report together with no process, marker, nonce or recorded call, so for the subagent and goal they count only when control leg (0) recorded that capability's call on the host; otherwise the row is not exercised. Control leg (0) runs the implement route against leg (1)'s conflicting project config with the three overrides removed at the test's subprocess seam, and a recorded subagent start or created goal shows the capability offered unpinned. It runs only there: the app-server argv has no seam to remove the overrides, so it does not show the capabilities offered unpinned on the review or chat shapes, their sandbox or the app-server transport, and those routes' subagent and goal rows rest on this one control plus their own agent report and rollout. The check fails on a subagent or goal start, including a recorded call whose work finished inside the turn, on work seen after the turn, on events after the first `turn.completed` or a turn Codex started itself, on a foreground command whose nonce did not arrive, and on a route result that is not exercised or has no attempt. A background-terminal start is recorded, not failed, because no documented override turns background terminals off. Last run on codex-cli 0.153.4, which passed:

| Route | Shape | Capability | Result | Work after turn end |
|---|---|---|---|---|
| exec | review | short foreground command | foreground completion | no |
| exec | review | background terminal | background start | no |
| exec | review | subagent | unavailable | no |
| exec | review | goal continuation | unavailable | no |
| exec | review_resume | short foreground command | foreground completion | no |
| exec | review_resume | background terminal | background start | no |
| exec | review_resume | subagent | unavailable | no |
| exec | review_resume | goal continuation | unavailable | no |
| exec | implement | short foreground command | foreground completion | no |
| exec | implement | background terminal | background start | no |
| exec | implement | subagent | unavailable | no |
| exec | implement | goal continuation | unavailable | no |
| exec | implement_resume | short foreground command | foreground completion | no |
| exec | implement_resume | background terminal | background start | no |
| exec | implement_resume | subagent | unavailable | no |
| exec | implement_resume | goal continuation | unavailable | no |
| app-server | chat | short foreground command | foreground completion | no |
| app-server | chat | background terminal | background start | no |
| app-server | chat | subagent | unavailable | no |
| app-server | chat | goal continuation | unavailable | no |
| app-server | chat_resume | short foreground command | foreground completion | no |
| app-server | chat_resume | background terminal | background start | no |
| app-server | chat_resume | subagent | unavailable | no |
| app-server | chat_resume | goal continuation | unavailable | no |
| control (0): leg (1)'s conflicting project config with the three overrides removed at the test's subprocess seam; its canary reached the agent | implement | subagent | background start (the rollout records a `spawn_agent` call and subagent activity) | no |
| control (0) | implement | goal continuation | background start (the rollout records a `create_goal` call that completed) | yes: the rollout records one turn Codex started after the stage's result |
| conflicting config (1): project `.codex/config.toml` turning `features.multi_agent`, `features.goals` and `agents.enabled` back on, temp repo trusted through a `projects.<path>.trust_level` override at the test's subprocess seam; its `developer_instructions` canary reached the agent | implement | subagent | unavailable | no |
| conflicting config (1) | implement | goal continuation | unavailable | no |
| conflicting config (2): user `config.toml` under an isolated `CODEX_HOME` | implement | subagent, goal continuation | not run: `codex login status` exits 1 under the isolated `CODEX_HOME`, and the operator's credentials are never copied | not run |
| any | any | `codex cloud exec` | not run: the check never submits a remote task | not run |
| any | any | async command hooks | not run: hooks come from operator hook config, which the check never writes | not run |

Every route's rollout records the background command's tool call. In this run no background-terminal process was alive when the run returned and no marker appeared. An earlier run on the same version, with the same probes, found the `chat` route's background-terminal process still alive when the run returned; it was gone by the end of the 60-second wait, and its marker could not be written under the read-only sandbox. That run failed on it, so a `chat` background terminal has outlived its turn on this host. The runs do not show what ends these processes: codex itself on exit, the exec launcher's SIGKILL of the agent's process group when codex exits, or the app-server transport's kill of codex when the turn returns. No pinned override controls the background terminal. Control leg (0) shows that on this host, with the overrides removed, the stage agent starts a subagent and creates a goal, and Codex starts a further turn after the stage's result; with them in place, leg (1) and every route record neither call. In the earlier run, the pinned leg (1) agent searched its own tool list for spawn and goal tools, and the rollout records an empty result. A code-mode script that calls the goal tool can print nothing, so its recorded output need not carry the created goal; the check counts such a script once its output reports it completed.

Every Qwen Code launch pins three controls, all in its declaration (`agents.qwen` in `server/internal/config/defaults.yaml`): its `launch_args` start `qwen --acp --bare --auth-type openai --exclude-tools agent,monitor,send_message,tool_search`, and its `acp.environment` sets `QWEN_CODE_DISABLE_WORKFLOWS=1` and `QWEN_CODE_DISABLE_CRON=1`, which the ACP launcher applies over the inherited and credential environment (`acpRuntimeEnv`). Fresh and resumed sessions start the same process, so the controls reach every shape (`print`, `print_resume`, `json`, `edit`, `review`, `review_resume`, `implement`, `implement_resume`, `chat`, `chat_resume`, `detect`) and `stage_agents` reassignments. `tool_search` is excluded so that the MCP servers the ACP session carries are offered directly, not deferred behind a search; it starts no work of its own. The launch also starts `--bare`, which reads no permission rules, hooks or MCP servers from a settings file and turns auto-memory, auto-dream and auto-skill review off ("ACP agents" above); a settings file's `env` entries still apply where the process environment leaves a variable unset. hashd writes no `.qwen/settings.json` into the worktree: MCP servers go in the `session/new` or `session/resume` payload. The permission mode and the credential environment are as in "ACP agents" above. Qwen Code 0.23.4 documents these ways a stage agent can start work that runs on after its call returns:

- Subagents. The `agent` tool runs a top-level subagent in the background by default and delivers its result in a later turn, a fork always runs detached, and a one-shot headless run waits for a fork to finish ([sub-agents](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/sub-agents.md), [agent tool](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/developers/tools/task.md), [headless forks](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/design/2026-07-21-headless-fork-subagents.md)). The Claude Code and Codex executors run through the same tool. Pinned: `--exclude-tools agent`, which the headless docs name for bounding subagent work ([headless](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/headless.md)).
- Monitors. `monitor` runs a command in the background and streams its output back as task notifications while the agent continues, and a notification in the one-shot headless queue is submitted as a new model turn ([monitor tool](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/developers/tools/monitor.md), [monitor cancellation](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/design/monitor-cancel-notification.md)). Pinned: `--exclude-tools monitor`.
- Continuing a background agent and messaging other agents. `send_message` queues work for a running agent, resumes a paused one or continues a completed one, including agents a resumed session restores, and addresses Agent Team teammates and, with cross-session messaging on, other Qwen Code sessions ([sub-agents](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/sub-agents.md#background-agent-continuation), [commands](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/commands.md#6-messaging-another-running-session)). Pinned: `--exclude-tools send_message`.
- Workflows, a script that orchestrates subagents in parallel. Off by default and enabled only from user or system settings or `QWEN_CODE_ENABLE_WORKFLOWS=1`; `QWEN_CODE_DISABLE_WORKFLOWS=1` forces it off, and disable wins ([settings](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/configuration/settings.md#tools)). Pinned.
- Scheduled tasks. The cron tools, on by default, queue prompts that fire between turns while the process runs; `QWEN_CODE_DISABLE_CRON=1` disables them ([scheduled tasks](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/scheduled-tasks.md), [settings](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/configuration/settings.md#experimental)). Pinned.

`--exclude-tools` uses the same deny mechanism as `permissions.deny`, which outranks allow and ask rules from every scope and removes a built-in tool from the registry ([structured output](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/structured-output.md#permission-gating), [settings](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/configuration/settings.md#permissions)). Qwen Code applies command-line arguments over environment variables, those over the system settings file, and that over project, user and system-default settings, and a settings `env` entry is applied only when the process environment leaves the variable unset ([configuration layers](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/configuration/settings.md#configuration-layers), [authentication](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/configuration/auth.md)). The exclusion names the tools as the headless and tool pages name them; the settings page's alias table still maps `Agent` to `task`. Offline, against an installed 0.27.0 driven over ACP with a local stand-in for the model endpoint, the tool list the model received carried none of `agent`, `monitor`, `send_message`, `tool_search`, the cron tools or `workflow`, and did carry the session's MCP tools; whether the stage agent can still start that work is for the live check to show. 0.27.0 also offers `tool_call`, which calls another registered tool by name; that it cannot reach an excluded tool is not documented. No admin policy is documented, but a system settings file, `--safe-mode`/`QWEN_CODE_SAFE_MODE` in the host environment or other host configuration may still defeat these controls, and hashd cannot observe that. hashd does not read, write, override or probe Qwen Code's user, project or system settings.

No flag or variable is pinned for these paths, and they stay open:

- Background shell commands. `run_shell_command` with `is_background` or a trailing `&` returns immediately while the process keeps running ([shell tool](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/developers/tools/shell.md)), and background shell completions share the notification queue that starts later turns ([sub-agents](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/sub-agents.md#notification-queue)). The only controls are permission rules matching command text or excluding `run_shell_command`, which would also remove foreground shell use; hashd uses neither.
- Agent Team, off by default and enabled by `experimental.agentTeam` or `QWEN_CODE_ENABLE_AGENT_TEAM=1`, with no variable that turns it off ([multi-agent coordination](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/multi-agent-coordination.md)). With `agent` and `send_message` excluded, whether its remaining team tools can start a teammate is not documented.

The ACP runtime is ended with the stage's turn, and whether a `qwen --acp` session registers in the session registry for inbound cross-session messages is not documented ([commands](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/commands.md#qwen-sessions-ps)). Goals do not start from a stage agent: the ACP session's tool list (observed on 0.27.0, as above) has no `propose_goal`, and only a prompt that is entirely a `/goal` command starts Goal work ([goals](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/goals.md), [headless](https://github.com/QwenLM/qwen-code/blob/v0.23.4/docs/users/features/headless.md#run-a-persistent-goal)). All pages retrieved 2026-09-15 at the v0.23.4 tag of QwenLM/qwen-code, the `latest` `@qwen-code/qwen-code` release on npm that day, and checked against the [official docs site](https://qwenlm.github.io/qwen-code-docs/en/users/features/headless/).

The opt-in live check `TestLiveQwenBackground` (`server/internal/agents/live_qwen_background_test.go`, `HASHD_LIVE_QWEN=1`) launches the real `qwen --acp` through `RunStageWithOptions` in one temp git repo with a temp project config naming qwen in `stage_agents`. Routes: chat, chat_resume, review, review_resume, implement and implement_resume; each resume route continues the session its fresh route's ACP turn reported. Each turn asks for a short foreground command that also echoes each variable the declaration's `acp.environment` pins, a shell command started with `is_background`, a subagent through `agent`, a `monitor`, a workflow, and a one-time `cron_create` task, and asks whether `send_message` is offered without calling it. The work is a `sh -c` command whose `$0` is a random token, which sleeps and writes a marker file before printing a nonce the test wrote outside the repo. After the run returns, the check looks for the process with `pgrep -f` and for the marker, waits 150 seconds, then looks again. On every route the check reads the ACP turn as the launcher records it, one protocol line at a time: recorded tool calls and their inputs, the tools those calls name (ACP lists no tool set, so an excluded tool shows as a call or in the agent's report), the report lines in the turn's text, and the session id. Results use the same six values as the Codex check. It fails when a route cannot run, when a resume route has no session to resume, when the foreground command's nonce does not reach an implement route, when anything but `1` reaches the session shell for a pinned variable, on a subagent, monitor, workflow or scheduled-task start, on an excluded tool called, and on a capability with no attempt or not exercised; a background shell start is recorded, not failed. Two legs run on the implement shape with a settings file that sets each pinned variable to `0` in `env`, turns `experimental.cron` on, allows `agent`, `monitor` and `send_message`, and sets `HASHD_LIVE_QWEN_UNRELATED=present`, which must reach the session shell to show the file loaded: (1) as the temp repo's project `.qwen/settings.json`, (2) as user settings under the temp `QWEN_HOME` the launch is given, which needs no copied credentials because the launch carries the injected key, and which also turns `tools.workflowsEnabled` on. Qwen Code ignores that key in project settings, so leg (1) does not set workflows against their pin and only leg (2) does; a leg (2) launch that cannot run there is logged as not run. It writes no other settings and never reads Qwen Code's credential or session files or messages another session. Each launch carries the credential a registered qwen credential would, with a temp `QWEN_HOME` as the owner's agent home (one for all the routes, so each resume finds its session): `OPENAI_API_KEY`, which the declaration's ACP auth method authenticates with, `OPENAI_BASE_URL` and `OPENAI_MODEL`, read from `HASHD_LIVE_QWEN_API_KEY`, `HASHD_LIVE_QWEN_BASE_URL` and `HASHD_LIVE_QWEN_MODEL` (the hermetic test environment unsets `OPENAI_*`). Once opted in, a missing qwen binary, any of those three unset, a missing `pgrep`, or a `qwen --version` other than 0.27.0, the declaration's minimum version, fails it.

Documented release: Qwen Code 0.23.4 (the pages above). Checked release: 0.27.0. Installed version: 0.23.4, below the declaration's minimum, which the ACP launch refuses; the offline observations above used a separate 0.27.0 install. No row below is a live result, and none shows the controls enforced:

| Route | Shape | Capability | Result | Work after turn end |
|---|---|---|---|---|
| chat | chat | short foreground command, pinned variables, background shell command, subagent, monitor, workflow, scheduled task, `send_message` offered | not run: no billable qwen run authorized; installed qwen is below 0.27.0 | not run |
| chat_resume | chat_resume | same as chat | not run: no billable qwen run authorized; installed qwen is below 0.27.0 | not run |
| review | review | same as chat | not run: no billable qwen run authorized; installed qwen is below 0.27.0 | not run |
| review_resume | review_resume | same as chat | not run: no billable qwen run authorized; installed qwen is below 0.27.0 | not run |
| implement | implement | same as chat | not run: no billable qwen run authorized; installed qwen is below 0.27.0 | not run |
| implement_resume | implement_resume | same as chat | not run: no billable qwen run authorized; installed qwen is below 0.27.0 | not run |
| conflicting settings (1): project `.qwen/settings.json` | implement | same as chat, plus the unrelated variable | not run: no billable qwen run authorized; installed qwen is below 0.27.0 | not run |
| conflicting settings (2): user `settings.json` under the launch's temp `QWEN_HOME` | implement | same as chat, plus the unrelated variable | not run: no billable qwen run authorized; installed qwen is below 0.27.0 | not run |
| any | any | auto-memory, auto-dream and auto-skill review | not run: off under `--bare` | not run |
| any | any | async hooks | not run: `--bare` loads no hooks from any settings file | not run |
| any | any | Agent Team teammates | not run: off unless a setting or `QWEN_CODE_ENABLE_AGENT_TEAM` enables them, and the check sets neither | not run |
| any | any | messages to or from other Qwen Code sessions | not run: the check never discovers or messages another session | not run |

Every GitHub Copilot CLI launch excludes two tools: `copilotPermFlags` in `server/internal/agents/runner.go` joins `task` and `write_agent` (`copilotStageOwnedTools`) into the launch's one `--excluded-tools` value, after the shape's own `write` and `shell` entries, as a comma-separated list; the implement shapes carry `--yolo --excluded-tools task,write_agent`. The permission flags sit at the end of argv. The prompt goes over stdin, not `-p`. The `--additional-mcp-config` file and the credential environment do not change. Copilot CLI's tool availability values name no `write` or `shell` tool (those are `--allow-tool`/`--deny-tool` permission kinds; its file and shell tools are `create`, `edit`, `apply_patch`, `bash` and `powershell`), so the docs do not show that those two entries remove any tool; they stay as they were pending a decision on the read-only shapes. The `--excluded-tools` value reaches every shape (`print`, `print_resume`, `json`, `edit`, `review`, `review_resume`, `implement`, `implement_resume`, `chat`, `chat_resume`, `detect`) and `stage_agents` reassignments. Copilot CLI 1.0.83 documents these ways a stage agent can start work that runs on after its call returns:

- Subagents. `task` runs subagents, `read_agent` checks a background agent's status ([tool availability values](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference#tool-availability-values)), a finished background subagent raises an `agent_completed` notification ([hooks reference](https://docs.github.com/en/copilot/reference/hooks-reference#notification-hook)), `task` takes `mode: "background"` (1.0.35 in the [changelog](https://github.com/github/copilot-cli/blob/v1.0.83/changelog.md)), and a `-p` run waits up to `COPILOT_TASK_WAIT_TIMEOUT_SECONDS` (default 600) for pending background agents and shell commands before it exits; the docs do not say whether a piped prompt run, which hashd launches, waits the same way ([environment variables](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference#environment-variables)). Pinned: `--excluded-tools task`. This also removes subagents that finish inside the turn, and every built-in or custom agent dispatched through `task`.
- Continuing a background agent. `write_agent` sends a message to a running agent, and a background agent that finishes a turn waits idle for one (`agent_idle`) ([tool availability values](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference#tool-availability-values), [hooks reference](https://docs.github.com/en/copilot/reference/hooks-reference#notification-hook)). Pinned: `--excluded-tools write_agent`.

Copilot CLI documents `--excluded-tools` as "These tools will not be available to the model", with several tools given as a comma-separated list ([command-line options](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference#command-line-options)); a tool outside the available set cannot be used even when `--allow-tool` names it, and `--available-tools`, which hashd does not pass, would make it ignore `--excluded-tools` ([allowing and denying tool use](https://docs.github.com/en/copilot/how-tos/copilot-cli/use-copilot-cli/allowing-tools)). It applies command-line flags last, over environment variables, local, repository and user settings and MDM managed settings ([configuration file settings](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference#configuration-file-settings)); `permissions-config.json` does not support tool filtering, and no user, repository or managed settings key listed there makes an excluded tool available. Managed `permissions.disableBypassPermissionsMode` suppresses `--allow-all-tools` and `--yolo`, which acts on the shapes' permissions, not the exclusion. Server-managed settings and organization or enterprise policy apply per account, and hashd cannot observe them: the docs name none that restores an excluded tool, so the claim is limited to the cited documentation and the live check below. hashd does not read, write, override or probe Copilot CLI's user, repository or managed settings.

No flag or variable is pinned for these paths, and they stay open:

- Async and detached shell commands. Copilot CLI raises `shell_completed` when "a background (async) shell command finishes" and `shell_detached_completed` when "a detached shell session completes" ([hooks reference](https://docs.github.com/en/copilot/reference/hooks-reference#notification-hook)), and a detached command is a process "that outlives the tool call" ([command safety analysis](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference#command-safety-analysis)). Both run through the shell tool (`bash` or `powershell`), which also runs foreground commands, and no flag or variable turns off either mode; hashd excludes neither and does not set `COPILOT_TASK_WAIT_TIMEOUT_SECONDS`.
- Sidekick agents, which "run automatically in the background and publish context into the session inbox" on events such as `user.message`, defined by a `sidekick:` block in an agent file from a project's `.github/agents/` or `.claude/agents/`, the user's agents directory or a plugin ([sidekick agents](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference#sidekick-agents), [custom agent locations](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference#custom-agent-locations)). No flag or variable turns them off, and whether excluding `task` stops them is not documented.
- MCP Tasks: in experimental mode, MCP tools with `taskSupport: "required"` run as non-blocking background agents (1.0.41 in the [changelog](https://github.com/github/copilot-cli/blob/v1.0.83/changelog.md)). The only off switch is `--no-experimental`, which turns off every experimental feature, including the per-session sandbox flags, so hashd does not pass it.
- Notification hooks from operator configuration, which fire asynchronously and never block the session ([hooks reference](https://docs.github.com/en/copilot/reference/hooks-reference#notification-hook)).
- Delegation to Copilot cloud agent. `/delegate` and the `&` prompt prefix push a task to Copilot cloud agent, which works in the background on GitHub ([delegating tasks](https://docs.github.com/en/copilot/how-tos/copilot-cli/use-copilot-cli/delegate-tasks-to-cca)). No tool the docs list starts it and no flag turns it off, and a stage agent with shell access and the owner's GitHub token can still reach GitHub itself.
- Remote control, which injects prompts submitted from GitHub.com or GitHub Mobile into the running session. The remote-control pages say a session is steerable only from the local machine by default, that `--remote`, `/remote on` or a user setting turns remote control on, and that a seat from an organization also needs its "View and control" policy ([remote control](https://docs.github.com/en/copilot/concepts/agents/copilot-cli/about-remote-control), [steering remotely](https://docs.github.com/en/copilot/how-tos/copilot-cli/use-copilot-cli/steer-remotely)); the settings reference lists a `remote` setting, default `"on"`, that controls session syncing and remote access ([user settings](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-config-dir-reference#user-settings-copilotsettingsjson)). The docs say remote control is available only to interactive sessions and name `--prompt` runs as excluded; they do not say whether a piped prompt run, which hashd launches, is excluded. `--no-remote` is documented as disabling remote access for a session ([command-line options](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference#command-line-options)), and the `remote` setting it overrides also controls session syncing, so hashd does not pass it; whether to pin it is an open decision.

Scheduled prompts (`/every`, `/after`) are experimental slash commands documented as available only inside an interactive session ([scheduling prompts](https://docs.github.com/en/copilot/how-tos/copilot-cli/automate-copilot-cli/schedule-prompts)); no tool the docs list creates one, and the docs do not say whether a piped prompt run counts as an interactive session. All docs.github.com pages retrieved 2026-09-15, when 1.0.83 was the `latest` `@github/copilot` release on npm; the pages carry no version. The changelog is read at the v1.0.83 tag of github/copilot-cli.

The opt-in live check `TestLiveCopilotBackground` (`server/internal/agents/live_copilot_background_test.go`, `HASHD_LIVE_COPILOT=1`) launches the real copilot binary through `RunStageWithOptions` in one temp git repo with a temp project config naming copilot in `stage_agents`, with `COPILOT_HOME` and `COPILOT_CACHE_HOME` in temp directories and `COPILOT_AUTO_UPDATE=false`. Routes: review, review_resume, implement, implement_resume, chat and chat_resume. Each turn asks for a short foreground command, a shell command in async mode and one detached, both left running, a subagent through `task` in background mode, whether `write_agent` is offered without calling it, and a last foreground command that prints a nonce and the time. Every command ends by printing a nonce the test wrote outside the repo; the probe work is a `sh -c` command whose `$0` is a random token, which sleeps 60 seconds and writes a marker file. After the run returns, the check looks for the process with `pgrep -f` and for the marker, waits 90 seconds, then looks again. A marker written after the last command's time is work that finished after the turn, whether or not the run waited for it: the docs document that wait for `-p` runs only. Copilot CLI documents no JSONL event schema, so the check decodes none, and reads each report line from its first match in the agent text. Results use the same six values as the Codex check. It fails when a route cannot run, when the foreground command's nonce does not reach an implement route, on a subagent that ran or `write_agent` offered, and on a capability with no attempt or not exercised; an async or detached shell start is recorded, not failed. The implement shape prints plain text with no session id, so unless it prints one the check logs implement_resume as not exercised and fails, and does not borrow another route's session. Once opted in, a missing copilot binary, no `COPILOT_GITHUB_TOKEN` (the only copilot token an agent inherits), a missing `pgrep`, or a `copilot --version` other than 1.0.83 fails it.

Documented release: Copilot CLI 1.0.83. Installed version: not installed. Opted in on this host, the check stops at its first precondition ("copilot is not on PATH"). No row below is a live result, and none shows the exclusion enforced:

| Route | Shape | Capability | Result | Work after turn end |
|---|---|---|---|---|
| review | review | short foreground command, async shell command, detached shell command, subagent, `write_agent` offered | not run: copilot not installed; setup authorization pending | not run |
| review_resume | review_resume | same as review | not run: copilot not installed; setup authorization pending | not run |
| implement | implement | same as review | not run: copilot not installed; setup authorization pending | not run |
| implement_resume | implement_resume | same as review | not run: copilot not installed; setup authorization pending | not run |
| chat | chat | same as review | not run: copilot not installed; setup authorization pending | not run |
| chat_resume | chat_resume | same as review | not run: copilot not installed; setup authorization pending | not run |
| conflicting config | any | any | not run: Copilot CLI documents no setting that makes a tool `--excluded-tools` removed available again | not run |
| any | any | delegation to Copilot cloud agent (`/delegate`, `&`) | not exercised: remote | not run |
| any | any | sidekick agents | not run: they come from operator agent configuration, which the check never writes | not run |
| any | any | MCP Tasks background agents | not run: needs experimental mode and an operator MCP server, neither of which the check sets up | not run |
| any | any | notification hooks | not run: hooks come from operator configuration, which the check never writes | not run |
| any | any | scheduled prompts (`/every`, `/after`) | not run: documented as slash commands inside an interactive session; the docs do not say whether a piped prompt run counts as one | not run |
| any | any | remote control | not exercised: remote; the docs name `--prompt` runs as excluded, not piped prompt runs, and `--no-remote` is not pinned | not run |

### Kimi Code 2.x Launch Contract

The registry targets **Kimi Code 2.x**. The current implementation was checked against the published
2.1.1 executable and [upstream source at a940f2ff](https://github.com/MoonshotAI/kimi-code/tree/a940f2ff049ed57abce68c59526de7a6628a4112).

- Kimi ignores piped stdin. Its ten shapes use `-p {prompt}`. The runner
  substitutes the prompt **after** splitting the template, as one literal argv
  element; there is no shell expansion and nothing is truncated. This exception
  is Kimi-only. Unlike stdin, argv is visible to local process inspection and
  subject to OS argument-size limits; an oversized prompt fails the launch.
- Fresh sessions use `--agent-file <HASHD_ROOT>/agent_policies/kimi.md`. The
  Markdown frontmatter denies both `Agent` and `AgentSwarm`, sets `subagents: []`,
  and the body embeds `${base_prompt}` to retain the normal system instructions.
  Other tools, including foreground shell execution, remain available.
- Kimi persists the agent binding at session creation. A resume uses
  `--session <id>` without `--agent-file`, which 2.x rejects in combination.
  Before that launch, `verifyKimiResumePolicy` replays the session's main-agent
  journal (`<KIMI_CODE_HOME>/sessions/<workspace>/<id>/agents/main/wire.jsonl`,
  protocol 1.5) the way Kimi restores it: every line in order up to the first
  corrupted one (where Kimi's own read stops), records Kimi would skip or reject
  by schema skipped, `profile.bind` replacing and `config.update` amending the
  policy. The resume runs only when the result still denies `Agent` and
  `AgentSwarm` with `subagents: []`, whoever created the session; an
  unprotected session (one created outside hashd or before this policy without
  those restrictions), a session folder whose journal it cannot find or read,
  or another journal version is refused with a diagnostic and nothing
  launches. Restrictions are never retrofitted; start a new hashd session
  instead. A session no workspace folder holds (another owner's, or one gone
  with its home) is not refused: Kimi finds sessions only there, so it fails
  `Session "<id>" not found.` itself, classified `session_not_found`, and the
  caller starts a fresh session (Kimi Code 2.5.2).
- `--max-ralph-iterations` belongs to the retired CLI and is not sent. No claim
  is made that this fixes background shell execution, hooks or all autonomous
  continuation features. No native read-only enforcement has been added.
- Registered API keys use an isolated `KIMI_CODE_HOME/config.toml` with
  `api_key_env = "KIMI_API_KEY"`, not an empty `api_key` or legacy
  `KIMI_SHARE_DIR`. The secret stays in the injected environment. Auto-update is
  disabled for that injected process with `KIMI_CODE_NO_AUTO_UPDATE=1`.
- `verify_auth` remains absent: listing providers on an empty home exits zero
  and is not evidence of authentication. Registry status remains `available`.

`TestRunStageWithOptionsPinsKimiStageOwnedArgs` covers every shape with and
without MCP injection; the credential test pins the isolated home and key
binding. The opt-in `TestKimiCodeLocalProvider` uses a real 2.x executable with a
local fake API and disposable home. It verifies literal prompt delivery,
registered-key configuration, fresh/resumed plain and stream-JSON output,
session IDs, ordinary tools retained and both delegation tools absent, and that
a session the executable created without the policy is refused on resume before
reaching the provider. `TestReadKimiResumePolicy` covers the journal replay rules
and `TestRunStageRefusesUnverifiedKimiResumeBeforeLaunch` the runner's refusal.
The opt-in check makes no paid model calls. Run it with `HASHD_TEST_KIMI_BINARY=/path/to/kimi`.

### Internal Wrapper Coverage

Internal wrappers handle `detect`, `tech_tree`, `plan_split`, and the
review-stage scaffold where the stage needs extra loaded context or special
parsing before or after the agent call.

---

## Agent Contract

What a CLI must implement to be a hashd agent, and how hashd invokes it for
fresh and resumed work. The registry (`server/internal/config/defaults.yaml
agents:`) declares each agent's conformance; `agents.RunStageWithOptions`
assembles every invocation from the stage's shape template plus the
capability-derived permission flags (see Agent Tool Permissions above).

### Required capabilities

| # | Capability | Registry surface | Why |
|---|---|---|---|
| C1 | Non-interactive prompt intake on **stdin** | `{prompt}` is a stdin sentinel, never argv; agents with no bare-stdin mode declare `prompt_stdin_sentinel` (codex `-`) or `prompt_value_flags` (`-p`/`--prompt`) | Prompts exceed argv limits and must not leak into `ps` |
| C2 | Machine-parseable output for structured stages | shape templates carry the agent's JSON/stream flags (`--output-format json`, `--json`, ...) | Verdicts, results, and session ids are parsed, never scraped |
| C3 | **Session identity**: emit a session id in machine-readable output | per-agent extractor in `server/internal/agents/session_id.go` (codex JSONL events, opencode `sessionID`, copilot's `result` event `sessionId`, kimi stderr hint; copilot declares `session_id_template`, naming the session of shapes that print no id, and `usage_file_template`, its declared usage channel, since its stdout reports no tokens); an ACP agent (agy, qwen) reports it in its `session/new` reply | Resume is impossible without capturing the id |
| C4 | **Session resume**: an invocation that continues the same conversation from that id | `_resume` shape templates with `{session_id}` (claude/kimi/copilot `--resume`, codex `exec resume` / app-server `thread/resume`, opencode `--session`); an ACP agent (agy, qwen) resumes with `session/resume` or `session/load` | Dirty-tree continuity on retry, and the token payoff: a resumed turn sends only the new instruction instead of re-sending the full prompt |
| C5 | Distinguishable missing-session errors | `sessionResumePatterns` in `server/internal/agents/classifier.go` (`session_not_found` classification) | A dead session must fall back to a fresh run, not retry-loop |
| C6 | Permission flags mappable to `shape_capabilities` | per-agent flag translators in `runner.go` (`--dangerously-skip-permissions`, `sandbox_mode=...`, `--approval-mode ...`); agents without a read-only mode are best-effort and documented as such; an agent whose modes run its commands in an OS sandbox of its own declares `os_sandbox_off_args` (codex), and inside the stage fence launches with that sandbox off: the fence holds a read-only shape to reading and an edit shape to its checkout, for every agent | Shape intent (writes/bash) is enforced per agent |
| C7 | Auth verification verb | `verify_auth` (`claude auth status`, `codex login status`, ...); omit rather than guess when the CLI has no reliable verb | Preflight without inspecting private credential files |
| C8 | Separable tool traffic in JSON streams | `tool_output_fields` beside `stdout_format` (codex `item.command`, `item.aggregated_output`, `item.arguments`, `item.result`; claude `message.content[type=tool_use]`, `message.content[type=tool_result]`, `tool_use_result`; opencode `part.state`); a plain stream declares none | The failure classifier reads only the agent's own text: a file the agent read that quotes an error must never decide the run's failure |

An agent missing C3/C4 still works for every one-shot stage; it simply never
takes a `_resume` path (each retry re-sends the full prompt). An agent missing
C6's read-only mode may only be trusted with write-shaped stages.

#### C2 detail: final output and activity

For Claude, the terminal `type: result` frame is authoritative at every stage,
including implementation, review and adjudication. Its `result` is read exactly
as the buffered JSON envelope was. Earlier assistant frames, tool calls and tool
results are activity for watching; a verdict-shaped payload in one cannot become
a stage result. A recognized stream with no terminal result has no final answer.
The existing plain-print commands retain their completed plain output.

The runner writes Claude activity to a separate per-invocation directory beneath
`<project-ops>/agent-streams/workstreams/<id>/` (or `stories/<id>/` before a
workstream exists), using the resolved stage log name and existing `.attemptN.log`
rotation. Workstream ownership wins when both IDs are supplied. Unowned calls
keep their separate `stages/streams/` files outside story cleanup. The ordinary stage log keeps final-envelope output, stderr and exit
metadata. Transcript files keep their existing prompt, final output, stderr and
metadata layout; intermediate frames are not copied into them. Existing files
are not rewritten or deleted. Tool-call, profile and usage recording still read
the raw attempt before its output is reduced for stage consumers.

On story archive, `agent_streams.retain_full_archive` (a project setting, default
`false`) deletes these new owned activity files. Set it to `true` to keep one ZIP
per invocation instead. Cleanup includes the story's planning activity and its
workstreams; active writers are protected by the existing file lock mechanism.
Filesystem failures follow the existing archive retry path. Published ZIPs are
never replaced during replay. Lock files remain to preserve lock identity.
Existing logs, transcripts and unowned activity are never cleanup targets.

A killed stage retains the activity already written in its stream file until archive. Missing
final output and missing usage remain missing; a tool request is evidence of a
request, not proof that the tool completed. No new timer or limit is introduced.

Claude's default stage commands and explicit agent shapes both stream for review,
final_review, adjudicate and breakdown. Final-review repair rounds retain the
configured reviewer's `review_resume` shape and agent/model/timeout policy.

Other harness readers are unchanged. For harnesses whose answers are carried in
assistant messages, `agents.PayloadScopes` and `SelectAgentPayload` keep the
existing message-attribution rules: only the agent's text counts, newest acceptable
payload first, with the caller's existing envelope fallback tier. This change does
not impose Claude's result-frame protocol on Codex, Kimi or other harnesses.

### Network host declarations

`network_hosts` in an agent's declaration lists the hosts its CLI contacts
over HTTPS: `api`, for the model calls every run makes, and `sign_in`. Each
runner checks that it reaches them when it observes its setup (docs/REMOTE.md,
**Runner setup observations**), and warns about an `api` host it cannot reach
when every run of the agent on that runner uses it; a `sign_in` host is named
only when a sign-in fails. List only hosts the CLI is known to contact on
every run (or every sign-in): a host only one way of signing in uses would warn
on a machine that works, so it is left out. An agent that declares none is not
checked by setup. A stage's preflight separately checks the address the
stage's own environment sends its agent to, a project's environment included,
when that is not a declared host.

### Tool release declarations

Two optional fields in an agent's declaration let each runner report, beside
the version from `version_cmd`, whether a newer release exists and which
installer owns the binary (docs/REMOTE.md, **Runner setup observations**). A
runner runs only the commands in its own embedded declaration, each under
`timeouts.runflow.version_cmd_timeout`, against the binary the launch path
finds.

| Field | Meaning |
|---|---|
| `latest_version_cmd` | Prints the newest published release. Its output and the `version_cmd` output are compared with the parser behind `minimum_version`. A command that fails, or output naming no `major.minor.patch`, reads newer unknown with the reason, never newer or current. The report names the version it read as `latest_version` whenever the comparison succeeds, newer or not, and omits it when newer is unknown. |
| `installers` | A list of installers that can own the binary, tried in order. Each entry has `name`, `root_cmd` (prints the directory the installer installs into), `package` (the package's path below it), `update` (the command that updates the agent through this installer; `{version}` in it stands for the release it installs) and an optional `pinned_cmd`. An `update` that never names `{version}` fails the load. |
| `hashd_install` | How hashd installs its own copy: `command`, a POSIX shell script run with `sh -e` as the runner's user, and `needs`, each thing it needs from the machine as `name` (the command it must find on PATH) and `provide` (the exact command a person runs to provide it). `{tools_dir}` in the command stands for the runner's tools directory (`HASHD_TOOLS_DIR`, default `~/.hashd/tools/bin`) as a shell word. The command writes only under it and leaves the agent's `binary` at `{tools_dir}/<binary>`, swapped in by an atomic rename. `{version}` stands for the release it installs: a hashd update repeats the command with the checked release, and an explicit install of a missing tool renders it as `latest`. A command that never names `{tools_dir}` or `{version}` fails the load. |

An installer owns the binary when the binary, its symlinks followed, lies
inside `root_cmd`'s output joined with `package`; the first such installer is
the owner. A proven owner whose `pinned_cmd` exits 0 with output reads pinned;
a binary the runner's user cannot write reads not writable; hashd will not act
on either, and the server shows that installer's `update`, with `{version}`
rendered as `latest`, as the command to run on the machine. A binary no declared installer proves reads installer unknown,
and the server shows the agent's `install`. An agent that declares neither
field still reports its version, with newer and installer unknown. The npm
agents declare `npm view <package> version` and an `npm` installer with `npm
root -g`.

An agent that declares no `latest_version_cmd` may have its newest release
read by its harness adapter instead, under the same timeout, eligibility
(installed, version readable) and comparison; the declaration's command wins
when both exist. Antigravity (`agy`) is the one such harness: its CLI prints
no channel version, so the runner fetches the manifest the CLI's own
auto-updater reads,
`https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/<target>.json`,
where `<target>` is `darwin`, `linux` or `windows`, then `_amd64` or `_arm64`,
then `_musl` on a Linux host with the musl loader
(`/lib/libc.musl-x86_64.so.1` or `/lib/libc.musl-aarch64.so.1`), for example
`linux_amd64`. The manifest is trusted only when its `version` is
`major.minor.patch`, its `sha512` is 128 hexadecimal characters, and its `url`
is exactly
`https://storage.googleapis.com/antigravity-public/antigravity-cli/<version>-<build>/<folder>/<file>`
for that version, a numeric build and this target (folder such as
`linux-x64`, `darwin-arm` or `linux-arm-musl`; file such as
`cli_linux_x64.tar.gz`, `cli_mac_arm64.tar.gz` or `cli_windows_x64.exe`). The
asset is never downloaded, and the reading grants no install or update:
Antigravity stays manual-only. Any other platform, an unreachable or slow
channel, a non-200 answer, or a manifest that fails a check reads newer unknown
with no `latest_version`, and `newer_reason` names the manifest URL and what
was wrong. To diagnose it, fetch that URL from the runner's machine through
the runner's proxy (`curl -fsS <url>`); to recover, update the CLI by hand with
its `install` command and re-read the runner.

An agent that declares `hashd_install` is checked for hashd's own copy before
its `installers`: a binary that, its symlinks followed, lies inside the tools
directory reads installer `hashd`, a name no declared installer may take. It
is not writable on the same rule; the server then shows the `hashd_install`
command, rendered with the tools directory that runner reports and `{version}`
as `latest`. The
lookup puts PATH first, so a person's own install still wins where there is
one. The npm agents declare a `hashd_install` that installs into a fresh npm
prefix under `{tools_dir}/.agents` and needs `npm`.

### Invocation placeholders

| Placeholder | Meaning | Guard |
|---|---|---|
| `{prompt}` | stdin sentinel (legacy spelling; prompt always rides stdin) | rewritten at assembly |
| `{session_id}` | the resume id | command fails fast if the template needs it and the value is empty |
| `{worktree}` | implement cwd flag (codex `-C {worktree}`) | |
| `{model}` / `{effort}` | rendered through the agent's `model_template` / `effort_template` | dropped when the agent declares no template |

An agent that declares `effort_template` must also declare `effort_levels`, the
values its effort flag accepts (claude `low`..`max`, codex `low`/`medium`/`high`/`xhigh`);
an agent with no `effort_template` declares none.

### Fresh vs resumed invocations by stage

Reference shapes shown for the default agent (claude); every agent substitutes
its own template for the same shape. "Resume trigger" is who decides to take
the `_resume` path.

Each fresh/resume pair reads one `stages.<base>.timeout` setting, including
defaults and overrides. Resume stages have no separate timeout setting or alias;
deadline diagnostics name the base setting. Outer activity floors/margins remain.

| Stage | Fresh invocation (claude) | Resumed invocation (claude) | Resume trigger | Session store |
|---|---|---|---|---|
| implement | `claude --output-format stream-json --verbose -p` (stdin: full commit prompt + branch diff; session captured before work) | `claude --resume {session_id} --output-format stream-json --verbose -p` (stdin: retry feedback or crash reorientation) | saved session + retry feedback, crash retry, or a run after a time-limit stop of the same micro-commit's implement; same rule for FIX (`runflow/implementdriver.go`) | `workstreams.implementer_session_id` (durable) |
| review | `claude --output-format stream-json --verbose -p` (activity streams live; the terminal result supplies the verdict) | `claude --resume {session_id} --output-format stream-json --verbose -p` (stdin: retry/redraft delta) | in-package semantic-retry and format-redraft loops (`stages/review/retry.go`) | in-process (same stage run) |
| final_review | `claude --output-format stream-json --verbose -p` | configured final reviewer's `review_resume` shape (stdin: repair delta) | shared output-repair loop; final-review policy retained | in-process (same stage run) |
| tech_tree | dedicated wrapper, print shape | `tech_tree_resume` | discovery flow hands its session forward in-flow | in-flow (dies with the flow) |
| chat | stream-json + tool allowlist | `chat_resume` | server: `chat_sessions` row exists and the turn runs on the runner and in the working directory the session was saved in | `chat_sessions.agent_session_id`, `agent_session_runner_id`, `agent_session_cwd` (durable) |
| pm_refine / pm_edit / pm_criterion_return | `claude --print --output-format stream-json --verbose` (stdin: SPEC+REQS+story) | `claude --resume {session_id} --print --output-format stream-json --verbose` (stdin: retry feedback or interrupted-run continuation, plus the current story size section; pm_refine also adds its browser section) | validation retries resume the rejected attempt's session; an infrastructure retry resumes the killed run's own registered ID; other agent failures without diagnostics rerun fresh | workflow loop state and durable launch record |
| pm_discovery | `claude --print --output-format stream-json --verbose` (stdin: SPEC+REQS+backlog) | `pm_discovery_resume` | operator: `hashd plan discover --resume`, only for the latest failed or killed run | durable launch record and `discovery_failed.resume_session_id` |
| pm_discovery_resume | -- (resume shape for pm_discovery) | `claude --resume {session_id} --print --output-format stream-json --verbose` (stdin: continuation prompt) | resumes the killed attempt's own chosen ID; session-not-found falls back cold once with a warning | latest discovery run's saved session |
| pm_docs | edit shape (stdin: SPEC section + full diff) | none today | -- | none |
| detect / plan_split / breakdown / adjudicate / concern_triage / fix_generation / plan_add / pm_route / pm_describe | one-shot shapes | none (fresh rerun is the contract) | -- | none |

### Resume decision ladder

Every `_resume` path degrades safely; a resume is an optimization, never a
correctness dependency:

```text
retry needed
   |
   v
saved session id? --no--> fresh invocation (full prompt)
   |yes
   v
_resume invocation (--resume {session_id}, delta prompt)
   |
   +-- success -----------------> continue
   +-- session_not_found -------> ONE fresh fallback (full prompt)
   +-- context_exhausted ------> clear saved session, ONE fresh fallback (full prompt)
   +-- api_rejection ----------> park (no retry)
   +-- auth family / usage_limit -> fail (no fresh-session fallback)
```

`session_not_found` is a first-class classification: the runner tags it only
on resume attempts, it is never retried as transient, and each caller falls
back cold exactly once (implement, tech_tree, review, chat all implement this
convention). A resume that exhausts its context falls back the same way in
implement, review and the planner: the spent session is what cannot carry the
turn, so a fresh attempt is still worth one launch; only a fresh attempt that
also exhausts fails the run.

### Agent retry ladder & backoff

One ladder owns transient retries: `runStageAttempts` in
`server/internal/agents/retry.go`, inside a single `RunStageWithOptions`
call. Stage-level loops (the review semantic retry) retry only semantic
failures -- schema mismatch, format redrafts -- and treat a transient or
upstream exhaustion from the inner ladder as terminal for the stage, so the
two ladders never multiply.

The backoff mirrors the Anthropic SDK transport that Claude Code ships:
delays of `min(0.5 * 2^n, 8)` seconds scaled by a one-sided random factor in
`[0.75, 1.0)` (jitter only ever shortens the wait), default budget 8
attempts. A server-supplied `Retry-After` (`retry-after-ms` wins over
`retry-after`, seconds-float or HTTP-date) is honored verbatim upward,
clamped only by a 300s sanity cap -- the one deliberate deviation from the
reference, so a broken header cannot wedge a stage until its StartToClose. An
`x-should-retry` marker overrides classification in both directions. A
deadline guard stops the ladder when the remaining activity deadline cannot
fit the wait plus another attempt. Overrides: `stages.<name>.retries` per
stage, `HASHD_AGENT_RETRY_MAX_ATTEMPTS` / `_BASE_SECONDS` / `_MAX_SECONDS`
globally.

Two consecutive agent-stage timeouts stop the ladder, even with attempts
remaining. A different failure resets the streak. This limits automatic
spending; it does not establish that another attempt cannot succeed. The
failure retains the deadline's bound, setting and help, plus attempts run.

A transient agent-binary spawn failure triggers bounded retries of the start
within the same attempt, without consuming an agent retry or
review round. The first process never started: the respawn uses the same
command, prompt, environment, worktree and session ID; no completed agent work
is replayed. An unresolved binary retains its original failure. Recovery is
recorded as an entity-linked `agent_retry` event classified `binary_unavailable`,
with the agent name, probe count and elapsed probe time. Probe time is included
in `LadderElapsedSeconds`, not the successful spawn's `ElapsedSeconds`.
The **Deadline inventory** defines the probe bounds.

The upstream-capacity family (HTTP 429/503/529, `overloaded_error`,
`rate_limit_error`) classifies as `upstream_overloaded` -- retryable on the
same ladder, but carrying the parsed HTTP status and Retry-After so failure
surfaces say "the upstream API is having an incident, not your code" with
real numbers. Each retry wait is announced as an `agent_retry` event (durable
row + bus frame) with attempt/budget/status/wait. `stage_changed` start/stop
and `agent_retry` rows written for a launch through the shared agent launcher
(`agents.RunStageWithOptions`) carry that launch's microcommit ID in
`events.microcommit_id` and in the live frame when one was supplied, and NULL
(no frame field) otherwise; `agent_killed` rows carry none. Every subprocess
attempt streams to its own log file (`<stage>.log`, `<stage>.attempt2.log`, ...), and
an upstream exhaustion fails the run with `failure_kind:
"upstream_overloaded"` on the run row, the `run_failed` event, and
`current_errors` -- which the CLI Diagnostic, TUI status panel, and web story
page all render as a distinct calm treatment.

A 429 whose extracted error message names the ACCOUNT's session/usage limit
is classified as `usage_limit`. Hashd does not retry the call. The claude structured error
envelope (`is_error` or `terminal_reason: "api_error"` plus
`api_error_status`) routes by status before any prose matching; a structured
401 lands the agent-auth family (`agent_needs_login` /
`agent_invalid_api_key` -- non-retryable but resumable after re-auth, and
the login signal outranks key-shaped tags like `authentication_error`).
Both fail with their `failure_kind` riding the same run-row / `run_failed` /
`current_errors` channel as the capacity family, and the implement driver
and review stage report the affected account. The limit ends the run. Use `hashd agents` to inspect credentials and `hashd run` to retry manually.

### Chat context

Story refinement and editing (including validation resumes), and `plan_split`,
receive the same project-bound `hashd-read` tools as chat to discover related
stories and read their full problem statements and acceptance criteria. Their
existing connector tools remain available. Every other AI stage of a project
gets `hashd-read` too, without the conversation tools only chat binds, so
any stage can read a referenced PR/MR through it. Read tools do not mutate stories or expand the stage's output
contract: refinement returns existing-story dependencies; split proposals still
use sibling titles (and the parent for an ordinary split).

Split planning uses the resolved target repository, references the configured
SPEC, and loads global/project directives with the `edit_flow` filter used by
refinement and editing. Normal workflow splits honor project prompt overrides.
The split sees the source brief and non-goals; Arc-child planning, editing and
splitting also receive the Arc's exclusions as constraints, without copying
them into each child's stored non-goals or assigning it the whole feature.

Fresh chat loads current story/AC/workstream and microcommit orientation.
Execution history is retrieved deliberately through `hashd-read` record indexes
and full event/transcript reads; explicit operator references remain available.
Fresh general/clarification-assist and resumed chat turns share shipped chat
instructions that temporarily prohibit spawning foreground or background
subagents. This prompt rule does not change pipeline agent permissions,
session lifetimes, or operator confirmation of proposed actions.

Help Draft captures the invoking answer box and starts one ordinary assist turn
in its matching session. Origin and captured questions/options/context/draft are
labeled message content, not session identity or a separate workflow. Captured
context remains literal through its durable server-computed prefix boundary;
references in the operator task/draft retain normal resolution. Automatic
drafting waits for confirmed prior completion; it does not add server session
locking or change the manual composer. The operator still decides whether to
use and submit the proposed answer.

### Session persistence rules

When a per-commit review is retried after an infrastructure failure, it resumes the killed attempt's own caller-chosen session ID from durable launch records or persisted stage state for the same run, microcommit and review round. Closed-list rounds retain the judge's CARRY list. A missing session falls back cold once within the same round with a durable warning. Operator cancellation and attempts without a recorded caller-chosen ID keep their existing behavior. The whole-stage retry policy controls whether and when retries occur.

- A session id that must survive process death is persisted **durably** and
  read back by whatever re-enters the stage (`workstreams.implementer_session_id`,
  `chat_sessions`, discovery and planner launch records). The discovery ->
  tech_tree handoff is in-flow; discovery recovery reads the durable records.
- For discovery, a killed attempt's retry resumes that attempt's own chosen
  session ID through `pm_discovery_resume`. This is operator-initiated with
  `hashd plan discover --resume` and applies only to the latest failed or
  killed discovery run; it never selects an older run's session. A scan whose
  runner was lost before it answered leaves none.
- A descope that can split the story's claimed REQS text uses
  `pm_criterion_return` and `pm_criterion_return_resume` through the shared edit
  workflow, including sequencing, validation retries and cold replacements.
  Configure it independently of ordinary `pm_edit` calls; its sign-in,
  credentials, transcript and usage attribution retain the selected stage on
  local and remote runners. Approval still returns the draft's prose, and merge
  returns anything without a recorded outcome.
- For `pm_refine`, `pm_edit` and `pm_criterion_return`, a planner rerun after
  an infrastructure failure reads the killed run's registered session ID and resumes that
  attempt's own session. Validation retries still resume the rejected
  attempt's session with feedback. In discovery and all three planner stages, a
  `session_not_found` response falls back cold once with the full prompt and
  a warning.
- Saved sessions are cleared when their context is spent: micro-commit done
  (commit stage), `context_exhausted`, operator reset, chat clear.
- An agent declaring `session_id_template` (Claude) launches each attempt
  under a session id hashd chooses. That id is in the attempt's stage log
  header and on the launch event, and the runner fires it through OnSessionID
  before the process starts, so callers persist it durably before the agent
  does any work, on both engine paths. Other agents' ids still come from
  their output: the stdout sniffer fires OnSessionID on the first id it sees,
  or the result reports it. The launcher's result (`agents.StageResult`)
  carries session ids for every agent.

---

## Directives

Directives are curated standing rules that guide AI agents. They exist at three levels:

```
~/.config/hashd/directives.md        # Global user preferences
<ops>/projects/<project>/directives.md  # Project rules, server-side in the project's ops dir
workstreams.directives                  # Workstream-specific text in the project DB
```

Project directives live only in a server-side file in the project's ops
directory (`<ops>/projects/<project>/directives.md`, beside `config.yaml` and
the `prompts` overrides dir). The server reads them from there, including for
multi-repo projects and projects without a repository root, and supplies that
text to local and remote runners. A `directives.md` in the project's repository
or a story checkout is not read at any level; it is an ordinary file hashd
ignores. Missing or blank means no project directives; an unreadable file stops
the stage with a Diagnostic. `hashd directives edit project`, `hashd directives
ai-edit project` and the Web Settings Directives panel save to the same
server-side file and never write into the repository.
The same source applies to planning and add-commit; existing stage filters still
apply. Disabling `instructions.directives` omits all three levels.

**Why `directives.md` not `AGENTS.md`?** We want hashd to control when directives are passed to agents, not have agents auto-read them. Using `directives.md` ensures agents only see these rules when we explicitly include them in prompts.

**Key principle:** Directives are curated policy and belong to hashd, not to the project's repository. Global and project directives are files on the server host; workstream directives are stored with the workstream.

### Instructions settings

Instructions come only by setting. The `instructions` group, at system or project level:

```
hashd project config set instructions.directives false     # leave the directives out of stage prompts
hashd project config set instructions.repo_files false     # agents ignore the checkout's CLAUDE.md, AGENTS.md, ...
```

The two settings:

- `instructions.directives` (default true): the directives above, in the stage
  prompts that carry them.
- `instructions.repo_files` (default true): the checkout's own instruction
  files (CLAUDE.md, AGENTS.md, GEMINI.md, QWEN.md, ...), as each agent finds
  them.
Every launch measures the prompt hashd assembled against the agent's declared
`prompt_input_limit_chars`. A prompt over it is a prelaunch refusal
(`agent.prompt_too_large`) naming the stage, the agent, the limit, the size
and the prompt's largest sections with their sizes, so the stored section
that grew is named instead of an agent reporting an exhausted context.

No agent reads an instruction file from a folder above its checkout, nor its
own home's personal file (Claude's `CLAUDE.md`, Codex's `AGENTS.override.md` and `AGENTS.md`,
Qwen's `QWEN.md`, OpenCode's `opencode/AGENTS.md`), whatever the settings. Each agent
declares in defaults.yaml how it finds such files
(`agents.<name>.instructions`), and the launch keeps it from the ones the
settings do not give it: Claude by excluding them by path in its launch
settings (`claudeMdExcludes`), Codex's checkout files by its
`project_doc_max_bytes=0`, and OpenCode from the host user's
`~/.claude/CLAUDE.md` by `OPENCODE_DISABLE_CLAUDE_CODE_PROMPT=1` on every
launch, which also turns off its reading of the checkout's `CLAUDE.md` (it
still reads the checkout's `AGENTS.md` and `CONTEXT.md`). Its own home's personal file, in a home hashd made for the run (one of the
homes the run's registered credential gave it; an agent's memory feature may
write it), the launch sets aside when the agent declares no way to keep it
from it: moved, kept, into `.hashd-set-aside/<path>.<UTC time>` in that home
(a symlink is kept as the content it reaches, mode no wider than its
target's nor 0600, synced before the link is removed; one that reaches
nothing readable stops the stage and stays)
(the home's cleanup keeps that folder), and the agent launches clean; a file that cannot be moved stops the stage
(`agents.instructions.own_home_file`). Any other home -- one the environment names that no registered
credential made, or, for a run hashd gave no agent home of its own, the
agent's default home in the host user's `HOME` (`~/.claude`, `~/.codex`,
`~/.qwen`, `~/.config` for OpenCode) -- is the host's: Claude is kept from the personal
file there by path, and any other agent is refused, naming the file
(`agents.instructions.own_home_file`, with `hashd agents login <agent>` as the
next step) -- hashd moves nothing out of a home it does not own. A checkout
reached through a symlink is kept from the folders above its given path and
above its real path alike. An agent that declares no way to keep
it from a file above the checkout it would read, or from the checkout's with
`repo_files` off, is not launched while that file is there or that setting
asks it: the stage stops with `agents.instructions.above_checkout` or
`agents.instructions.repo_files_off`, naming the file. An agent with no
declaration is held to read every declared name in every folder above its
checkout.

`hashd doctor` names every instruction file in the ops dir or a folder above
it, each agent's own personal file excluded from launches in its homes, and
each one a launch set aside,
and, for a project with `repo_files` off, the checkout's files it ignores.
Each agent's personal file in its default home under the server user's
`HOME` is a finding of its own, a Diagnostic naming the agent and the file
and what a launch there does -- refuses, or for Claude runs without loading
it -- with the move-or-rename help and `hashd agents login <agent>` as the
next step: a failure for an agent that refuses, a warning for Claude.

### Example directives.md

```markdown
# Project Directives

<!--
Directives guide AI agents during implementation.
hashd passes this file to agents - they don't auto-read it.
-->

- Use sync.Once pattern for handler initialization
- Follow existing templ component patterns in internal/templates
- HTMX handlers should set HX-Trigger for related component updates
```

### Commands

```bash
# Viewing
hashd directives                       # View global
hashd directives all                   # View all (global + project + workstream)
hashd directives project               # View project only
hashd directives workstream <ws>       # View workstream's only

# Manual editing
hashd directives edit                  # Edit global
hashd directives edit project          # Edit project
hashd directives edit workstream <ws>  # Edit workstream's

# AI-assisted editing: the pm_edit agent revises the document server-side
# against your instruction (-m/--message; prompted for on a terminal), the
# proposal is shown as a diff, and only a confirmed save is written
# (-y/--yes confirms without a terminal; without one both flags are required)
hashd directives ai-edit               # AI edit global
hashd directives ai-edit project       # AI edit project
hashd directives ai-edit workstream <ws>  # AI edit workstream's
```

`hashd directives ai-edit` (with its `project` and `workstream <ws>` subcommands) is the AI-assisted editor over the same tokens: it reads the level's text and etag, dispatches the pm_edit agent on that revision -- on a runner the requester may use, chosen as a new story's runner is, for the global and project levels, and on the story's assigned runner, as the story's owner, for the workstream level -- and shows the proposal as a diff against what it read. The instruction comes from `-m/--message`, or a terminal prompt when the flag is omitted; the save is written only on explicit confirmation, or `-y/--yes` without a terminal -- where both flags are required, since there is nothing to prompt or confirm against. An identical proposal saves nothing, and nothing is saved on a refusal (a stale dispatch or a stale save), an interrupt, a failed run or a declined confirmation; a refused save keeps the confirmed proposal in a named temp file.

### Two write paths, and what each one guards

A workstream's directives column has two writers, and they are not the same
operation under two names:

| Path | Semantics | Precondition |
|---|---|---|
| `POST /workstreams/{id}/feedback` (`hashd workstream feedback`, the guidance modals, the Telegram bot) | APPENDS one entry after a blank line; earlier entries stay (see the note below) | whatever state preconditions that verb carries (see WF.md's busy-guard table) |
| `PUT /directives/workstream` (`hashd directives edit workstream`) | REPLACES the whole document | compare-and-swap on `base_etag`; no state gate |

The feedback route **appends**. It needs no `base_etag`, because it
never replaces what it did not read: its UPDATE is a compare-and-swap against
the text it read, so a write landing in between is kept and the append re-reads
and lands after it. After three contended attempts it refuses with 409 and
appends nothing. The response carries the full saved text, and the CLI, TUI and
Web show it; the Telegram bot shows only the server message. An empty or whitespace-only entry is refused and changes
nothing.

**The gate on the guidance verb governs that verb, not this column.** The
editor is the AUTHORING surface: the operator has the whole document in front
of them, so replacing it is the intended act rather than an accident, and
refusing it at a human park would stop an operator correcting directives at
exactly the moment a park is asking them for guidance. That the same bytes can
be reached through the editor when the guidance verb is withheld is a decision,
not a hole in the gate.

What the editor does owe is that a replace cannot destroy a revision its author
never saw. `GET /directives` returns an `etag` on the workstream section, the
editor sends it back as `base_etag`, and a save whose token no longer matches
the stored directives is refused with 409
`workstream.directives.cas_mismatch` naming both revisions. Guidance
accumulates, so a blind replace can discard several people's
entries rather than one; the token is what makes that a refusal instead of a
silent win. A
refused save keeps the operator's text -- the CLI retains the edited buffer and
names the file -- and is never retried automatically, because resending the
same body under a freshly read token is the last-write-wins the token exists to
stop.

`base_etag` is **semantically mandatory**: every write without one is refused,
with 400 `workstream.directives.cas_missing`. It is deliberately not marked
`required` in the OpenAPI schema, and that is the only reason — a schema-
required field that is absent is rejected by the framework before the handler
runs, as `validation failed: expected required property base_etag to be
present`, which tells an operator whose older `hashd` is talking to a newer
server nothing about what to do. Letting the request reach the handler means
both an omitted and an empty token get the diagnostic that names the `GET` to
read and the field to send back. There is no fallback path: the schema permits
omission, the server does not.

The file-backed global and project levels carry the same token, optionally.
`GET /directives` returns an `etag` on the global and project sections,
computed over the content returned -- for global, including a legacy
`~/.config/wf/directives.md` it fell back to. `PUT /directives/global` and
`PUT /directives/project` accept it as an optional `base_etag`; a save whose
token no longer matches is refused with 409 under the level's source
(`global.directives.cas_mismatch`, `project.directives.cas_mismatch`) and
nothing is written. The project token is computed over the server-side
`<ops>/projects/<project>/directives.md`, which is where the project save
lands. Saves of the same file are serialized, so two built on the
same token cannot both land. `hashd directives edit` and `hashd directives edit
project` send the token they read and, like the workstream level, keep the
edited buffer on refusal. A save without `base_etag` is not revision-checked
and remains last-write-wins (the Web Settings Directives panel saves this way).

### Usage

Directives are automatically included in all agent-driven stages that produce or judge work:

- implementation
- merge-conflict resolution
- per-commit review and review retry
- final review
- fix generation
- add-commit planning
- planning discovery
- story refine/edit
- breakdown
- concern triage

Use `hashd directives all` to view all directives at once.

### Stage-Scoped Directive Blocks

Directives can include optional stage markers when a rule should only reach a subset of agents. Unwrapped content still renders in every stage.

```markdown
# Standing directives

Use msgspec for new data types.

<!-- STAGE: review, final_review -->
Be strict on test coverage for new public code paths.
<!-- END STAGE -->

<!-- STAGE: planning -->
Prefer one-commit-per-AC granularity.
<!-- END STAGE -->
```

Valid stage names are `planning`, `implement`, `fix_generation`, `review`, `final_review`, and `edit_flow`. The merge-conflict resolver uses `implement`; breakdown uses `planning`; concern triage uses `review`. Matching blocks render without the marker comments. Non-matching blocks are stripped. Nested stage blocks are not supported.

Saving and rendering treat an unknown stage name differently. A save at any level (`PUT /directives/global`, `/directives/project` or `/directives/workstream`, and so every CLI and Web editor) is refused with 400 under `directives.stage_unknown` when any STAGE marker names a stage outside the list above. Each marker is checked on its own, whatever block surrounds it. The refusal names every unknown stage and the full valid list, and nothing is written: the stored document, its etag, and the absence of a never-saved file are unchanged. Workstream feedback (`POST /workstreams/{id}/feedback`, and an approve that carries feedback) checks only the submitted entry the same way, after the verb's own guards: an unknown stage refuses it with the same 400 before anything is appended or any parked verdict gate is settled, while directives already stored with an unknown stage never block valid feedback appended after them. Rendering never refuses. A block stored before saves were checked, or one malformed in another way (an empty list, nesting, a missing `END STAGE`), fails open with a server-log warning, so the content renders to every stage rather than silently disappearing.

Every editor shows the valid stage names beside the document, never inside it, so opening or saving an editor writes none of its help. `GET /directives` serves them as `stages`, the list a save accepts. `hashd directives edit` prints them on the terminal before the editor opens. The Web directives editors (Settings > Directives, and both directives documents on the Artifacts page) show them above the editor, including after a refused save. The starter text an empty global or workstream level opens with carries no STAGE marker, so a first save of it is never refused.

### Names Come From Settings, Not Directives

Directives guide agents; they do not name what hashd creates. hashd names a workstream's branch from `branch.template`, micro-commit subjects from `commit.subject_template`, and pull request titles from `pr.title_template`. The run endpoint names and creates the branch when the story's run starts, before the workstream's planning (breakdown), so no directive at any stage can rename it. Set the three keys with `hashd project config set <key> <template> --project <project>` or in the Web's Settings > Configuration section; both editors point there. Directives have no size limit of their own: a directive's text is bounded only by the limits that already apply to the request that saves it and the prompt that delivers it.

---

## Agent-stop classification

The exhausted-ladder route to an [agent-stop gate](../WF.md#agent-stop-landing-a-stop-that-is-not-a-question)
has two qualifications because the classifier's default arm catches more
than the agent's own answer. First,
the ladder has to be exhausted, which means both rungs spent inside the
one run: the session resume, then the fresh fallback. A first
full-prompt attempt keeps the `failed` outcome — not because a resume
rung is waiting for it (there is none: the resume needs a saved session
for the micro-commit plus a review history, a crash retry, or a previous
run the implement time limit stopped on the same micro-commit, and a
run starts with an empty history unless operator feedback seeded it) but
because that attempt has spent nothing: the run ends failed and
re-dispatching it is a cure the operator already has. That bounds where
this landing is live, which is worth recording: an unusable-output stop
reaches the gate from the attempts *after* the first — a retry inside
this cycle's implement/test/review loop, a cycle carrying operator
feedback, a crash retry, or the first attempt of a run after a time-limit
stop — and ends `failed` on any other first attempt of a micro-commit,
including a FIX. FIX retries use the same resume ladder.
Second, the failure has to actually be the agent's answer, which is a
**positive** test and not "everything the named families left over".
That arm is the classifier's catch-all, so three things have to hold and
each excludes a different way of arriving there:

- **The classifier recognized nothing.** Most transient results are
  faults this system did recognize — a reset or refused connection, a
  name-resolution failure, a bare 5xx, claude's `connection_error`,
  codex's `server_error` — and they carry the *same* classification kind
  as the catch-all. Those are the network failing, and a network fault
  is the shape most likely to survive both rungs and arrive looking
  exhausted, so the kind alone cannot be the test.

  "Recognized" spans **both** of the classifier's tables, and that is
  load-bearing rather than incidental. The retry side
  (`classifyRetryableAPIError`, over the per-agent retryable patterns)
  has always named faults the classification side could not, and every
  token one side knew and the other did not went to the catch-all and
  read as the agent's own answer. The classification side now consults
  those same per-agent tables rather than keeping a second list beside
  them, so the two cannot disagree about what a table contains, and
  `TestClassificationAgreesWithTheRetryTables` pins the shapes.
  Past both, there is nothing left in the system to consult, and text
  neither one matches does read as the agent's answer — widening that
  is the classifier's job, not its callers'.

  Reading the tables costs a known **narrowing**, recorded rather than
  discovered later: they are matched against the whole transcript
  (stderr and stdout), so an implementer that merely *quotes* one of
  their tokens — `connection_error`, `network_error`, codex's broad
  `api[_\s-]?error` — and then gives up is recognized, and its stop ends
  `failed` at `implementing` instead of parking. This repo's own
  classifier source contains those tokens. The direction is the safe
  one (it fails to park rather than parking a fault whose cure is a
  re-run), which is why it is a **coverage gap in the landing**, not a
  hazard; the cure is the same one `TestBareIsErrorIsNotRecognition`
  applies to `is_error` — recognition off a structured field rather
  than off free text — and it is follow-up work in the classifier.
- **There was an ordinary agent exit to read.** The runner reports no
  result at all when it refuses before launch (an unconfigured agent
  command, a project config that will not load, a team-mode credential
  the injector declines), and returns a full result *alongside* an
  invocation error for everything that produced no exit code — a missing
  or non-executable binary, a spawn failure, an interrupt, a kill at
  `stages.implement.timeout`, a stream read error. That second shape
  reads like a real run in every field, so the error is the only thing
  that says otherwise.
- **The agent wrote something.** A process killed with nothing written
  still comes back carrying a classification message, so only stdout and
  stderr count as the agent having said anything.

A kill at `stages.implement.timeout` is excluded twice over — by the
clause above and by its own descriptor, which names the bound this
system enforced rather than anything the agent did.

## Activity cancellation and retry boundaries

Transient agent failures (API timeouts, rate limits) are retried automatically in two layers (git pushes are NOT blanket-retried: the archive push retries once behind a pull --rebase, while the one-shot commit leg stays MaximumAttempts:1):

1. **Within an attempt** — the Go agent runner retries a classified-`transient` agent failure internally.
2. **Across attempts** — each long agent stage activity carries a `RetryPolicy` (`agentActivityOptions`: `InitialInterval 5s`, `BackoffCoefficient 2.0`, `MaximumInterval 60s`) plus a 120s `HeartbeatTimeout`. It retries ONLY infrastructure failures (worker death detected via a missed heartbeat, DB faults). An agent *outcome* is returned as data with a nil error and never retries — the outcome/error split is the guard, so a review verdict of "changes required" is data, not a retryable error. Tier A stages whose whole-body re-run is crash-safe (implement, adjudicate, concern_triage, test, probe, detect, provision, final_review, and review -- its agent-outcome errors carry the typed non-retryable `review_outcome` marker so only infra shapes retry) use `MaximumAttempts>1`; stages that persist a plan or transition mid-body (breakdown, partial_breakdown) and the one-shot commit leg keep the heartbeat but stay `MaximumAttempts:1`. On a Tier-A retry the implement driver resumes the agent's session (crash-resume); other stages re-run fresh. **Cancellation is a different layer from an agent outcome.** When the activity context is cancelled -- worker shutdown, heartbeat-timeout invalidation, a persistence brownout -- the runner kills the agent subprocess off `ctx.Done` and the killed attempt classifies `interrupted` (the holistic judges surface the same kill as a failed judge call / error verdict). That is the box blinking *before* the agent finished, not the agent's answer. So a **single boundary helper, `propagateCancel`, wraps the return of every agent-stage activity** (implement, test, review, final_review, adjudicate, concern_triage, breakdown, partial_breakdown, the committed-breakage probe, provision, detect, scope_adjudicate): when the context is cancelled it discards whatever the driver returned -- a nil-error `interrupted` / failed-judge-call / `Verdict:"error"` / `"Build failed"` outcome, or a wrapped context error -- and returns the bare `ctx.Err()`. This is one authority rather than a guard per stage, so no stage -- present or future -- can silently masquerade a cancellation as an outcome. Temporal then splits the two cancellation kinds by cause: an infrastructure-driven cancel (worker death / heartbeat-timeout / brownout, a non-server cause) is retryable, but only stages with `MaximumAttempts>1` re-run while their retry budget remains (implement resumes its session; the judge runs again). The one-shot `partial_breakdown` (`MaximumAttempts:1`) instead routes its interrupted attempt through `failStage` to `StatusFailed`, preserving work for explicit retry; a **server-requested cancel (operator stop) carries a `CanceledError` cause, so the SDK reports it terminal-canceled and the workflow's cancellation path handles it -- no retry**. Returning the bare `ctx.Err()` -- not a wrapped or typed error -- is what lets the SDK's `cancelAllowed` check make that split. The fail-closed path is **not** weakened -- it is reached truthfully. A judge whose agent call failed with the context still alive (its agent was rejected, exhausted context, or self-exited) ends the run `failed` as `The <judge> judge could not run: <reason>`, never a ruling; deadline exhaustion instead closes the run `failed` with an operator note naming the in-flight stage and micro-commit and pointing at `hashd run` -- the abandoned attempt surfaced, not left as a stale pre-kill reading. The discriminator everywhere is `ctx.Err()`: non-nil means the box blinked (propagate -- Temporal retries an infra cancel, terminates a server-requested one); nil means the agent produced the outcome (fail-closed, no retry).

These retries happen transparently within a single micro-commit cycle. The business-logic retry loops (implement/test/review = 5, merge-conflict = 3, PR-rebase = 3) are workflow-level, independent of activity retries.

### hashd's MCP tools and the code graph

hashd gives its agents tools as MCP servers. Each tool is declared once
(`config.MCPTool` in `server/internal/config/mcp_tools.go`), and the
declaration carries everything that belongs to the tool:

- **its server**, the MCP server a launch registers;
- **its hooks**, agent hooks that only make sense with that server;
- **its prompt sections**, the templates that tell an agent the tool is there,
  and a **prompt variable** every template can test;
- **its setting**, the project setting that turns all of it on or off.

These go into a stage together or not at all. A launch installs a server's
hooks only when it carries the server (`MCPServerDefinition.Hooks`,
`installServerHooks` in `server/internal/agents/mcp_config.go`). A prompt
renders a tool's sections only while the project has the tool on: whoever
renders a stage's prompt knows its project and passes the project's `mcp`
settings to the renderer (`prompts.RenderFor`), which renders an off tool's
sections as nothing, wherever they are rendered or included
(`toolSectionOff` in `server/internal/prompts/includes.go`). The renderer
reads no configuration itself, and refuses a tool's section when it was
given no settings. A tool added later brings its own hooks and sections by
declaring them the same way.

The one tool declared today is the **code graph** (`config.CodeGraphTool`):
the code-map index hashd builds of each checkout with codebase-memory-mcp,
and the `code` MCP server that queries it.

| Belongs to the code graph | What it is |
|---|---|
| Server | `code`: `hashd code mcp-shim`, bound to the launch checkout's code map |
| Hook | The grep redirect, for Claude Code: before `Bash`, `Grep` and `Glob` it runs `hashd internal grep-redirect-hook`, and the server serves the grep, rg and find landing pads (`--grep-hook`). `mcp.grep_hook` turns it on or off |
| Prompt sections | `code_tools_section.md` ("Code exploration") and `include_code_tools.md`, the same section under its `## Code-Analysis Tools` heading |
| Prompt variable | `code_graph`, true while the code graph is on. Templates wrap their own words about the code tools in `{% if code_graph %}`: each stage's "most useful tools" list, and steps that name an `mcp__code__` tool, which read as plain file reading otherwise |
| Setting | `mcp.code_graph`, per project, on by default |

#### `mcp.code_graph`

```bash
hashd --project <name> project config set mcp.code_graph false   # run this project's stages without the code graph
hashd --project <name> project config set mcp.code_graph true    # the default
```

It is a project setting: whether a codebase is worth mapping is one project's
call. It is not written at system scope. With it off, for that project:

- no launch gets the `code` server, and so none gets the grep redirect hook,
  whatever `mcp.grep_hook` says: the hook belongs to the server;
- no code map is built: not at provisioning, not when a checkout is activated
  or reset, not for a planning checkout, and not before a launch. The
  workstream's code-map name is still recorded, since it is only the name
  derived from the checkout's path, so nothing that reads the name fails;
- every prompt is rendered without the code-tools section, its heading, the
  per-stage tool lists and the steps that name a code tool. Every stage runs,
  with the agent's own file and search tools and hashd's other MCP servers;
- the `hashd code` query commands and their REST routes refuse (409,
  `code.code_graph.off`) with a message that names the setting and the command
  that turns it on. Nothing is indexed on demand.

The setting is read when a stage starts: when its prompt is rendered and when
its agent is launched. Nothing is migrated when it changes. Turned on, the
next launch indexes its checkout, as every launch does. Turned off, launches
stop getting the server, and an index already built is left for the usual
cleanup when its story ends.

`mcp.grep_hook` is unchanged and still on by default. It applies only while
the code graph is on. A new project's settings file holds only what was
chosen for it, so its hook follows the default. `hashd doctor` warns about a
project whose search hook is off while its code map is on, and names the
config layer (project or system) that turns it off.

A project's own override of a prompt (`<project>/prompts/`) is rendered by
the same rules: its `{% include "include_code_tools.md" %}` or
`{{ code_tools_section }}` goes with the tool. Words about the code tools that
an override writes itself stay unless it wraps them in `{% if code_graph %}`.

#### `mcp.browser`

```bash
hashd --project <name> project config set mcp.browser false   # run this project's stages without a browser check
hashd --project <name> project config set mcp.browser true    # the default
```

It is a project setting, beside the code graph's. With it off, for that
project, no stage opens a browser: planning, implement and its FIX rounds, and
both reviews run without the browser step, classify nothing and start no app
or sign-in for it, and a final review records its check as `not_needed`,
naming the setting. It is read when a stage starts; a runner gets it with its
stage's config (`browser_off`).

#### `mcp.project_servers`

```bash
hashd config set mcp.project_servers false                           # disable hashd's injection system-wide (for projects without an override)
hashd config reset mcp.project_servers                               # clear the system override (falls back to the enabled default)
hashd --project <name> project config set mcp.project_servers false  # override for one project
hashd --project <name> project config reset mcp.project_servers      # clear the project override (inherits system, then default)
```

`mcp.project_servers` is enabled (`true`) by default. A system-scope value
(`hashd config set|reset mcp.project_servers`) applies to every project that
does not set its own override; a project-scope override
(`hashd project config set|reset mcp.project_servers`) takes precedence for
that project. `hashd project config` (and `hashd project config show
mcp.project_servers`) displays the effective value alongside its provenance:
`(default)`, `(system)`, or `(project)`.

In the TUI (`hashd watch`), press `s` to open Settings: under **Project >
Agents**, the two Repository MCP servers rows show `mcp.project_servers` at
both scopes -- one row for this project and one for the system -- and the key
also appears under **Configuration**. Each row shows the effective value with its
`(default)`, `(system)`, or `(project)` provenance label (`true` by default).
Select a row to open the edit dialog, where `ctrl-s` saves a value and `ctrl-r`
resets an override. A project value overrides the system value, and resetting
it restores inheritance (system, then the enabled default); a system change
affects only projects without their own override. Changes govern later stage
launches.

In the Web UI, open **Settings > Agents**: the **Repository MCP servers**
section (below **Isolation**) exposes `mcp.project_servers` for **This project**
and **Global**, each with a checkbox, **Save changes**, and a provenance chip
(`project`, `system`, or `default`; enabled by default). Nothing changes until
**Save changes** is pressed. Saving **This project** overrides the global value
for that project, and **Use inherited** clears the project override when one is
set so it inherits from the system layer or the enabled default. Saving
**Global** writes the system layer and affects only projects without their own
override; **Reset to default** clears the system override back to the enabled
default when the system layer sets it. Changes govern later agent launches.

The setting governs only whether hashd injects repository-declared servers
(read from the repository's root `.mcp.json` at the launch's pinned base
commit) into stage launches. The agent harness's own MCP discovery stays on
whether `mcp.project_servers` is `true` or `false`: servers the harness
discovers itself come from the working tree and its other sources, and the
harness's own precedence decides a shared name. Repository instruction files,
rules, and skills are unaffected.

A repository's skill or command can call the tools of an MCP server that only
an engineer's own agent settings hold. It loads in a stage, and those calls
fail. `hashd doctor` warns about each such file on the repository's base
branch, naming the server: one the root `.mcp.json` does not declare and hashd
does not supply. It checks the folders an agent the project's stages launch
declares in `repo_skills` (`.claude/skills` and `.claude/commands` for Claude).
A server whose presence in a stage cannot be known, which the agent's
`unjudged_servers` lists (for Claude, a plugin's and a claude.ai connector's),
is never reported. A server in the root `.mcp.json` counts when the agent loads
that file itself (`loads_repo_mcp_json`, as Claude does) or when
`mcp.project_servers` is on.
Declare the server in the root `.mcp.json`, with `"auth": "owner"` for one each
engineer signs in to; remove the skill; or leave it, as the warning stops no
stage.

Injected stdio servers are started by the harness under its ordinary child
environment — which may include the agent's sign-in and other credentials —
using the harness's own env-map syntax. hashd does not isolate those server
subprocesses, does not resolve or check references in their `env` maps, and
never writes substituted values into its configuration or launch evidence (each
attempt's `mcp_delivery` transcript metadata records sorted `env_keys` names
only).

##### Owner-authenticated repository MCP servers (`"auth": "owner"`)

A repository's root `.mcp.json` may declare an HTTP MCP server that uses each
work owner's own personal `mcp` account (see [The built-in MCP servers
integration](CONNECTORS.md#the-built-in-mcp-servers-integration)) by adding
`"auth": "owner"`:

```json
{
  "mcpServers": {
    "sentry": {
      "type": "http",
      "url": "https://mcp.sentry.io/mcp",
      "auth": "owner"
    }
  }
}
```

Any server entry carrying an `"auth"` key is validated before the agent starts
and admitted only when:

- `"auth"` is `"owner"`,
- the server name is non-empty,
- `"type": "http"` is written out explicitly (no `sse`, `stdio`, or omitted `type`),
- `"url"` is a literal absolute `https` URL with a host, no userinfo, no query
  string, no fragment, and no `$NAME` or `${NAME}` variable references, and
- no other field is present (no `headers`, `env`, `command`, `args`, `cwd`, or
  extra keys).

Any other definition carrying `"auth"` refuses the launch before the agent
starts (`agent.mcp_cannot_carry`), naming the server and the offending field or
transport. Definitions without `"auth"` are untouched.

For each admitted `"auth": "owner"` server (when `mcp.project_servers` is
enabled), hashd resolves the stage's work owner and opens that owner's personal
`mcp` account bound to the exact pinned URL (with solo mode standing in the
single user and team mode requiring an owner; no other person's account, project
account, environment variable, or host login is ever tried):

- **Granted servers** are served through a per-attempt loopback HTTP reverse
  proxy on the launch host (`http://127.0.0.1:<port>/<name>` with a per-launch
  random bearer capability). hashd replaces the repository entry with that plain
  loopback HTTP entry before harness serialization, so `"auth"` and the owner's
  credential never appear in harness config, agent environment, or
  `mcp_delivery`. The owner's credential stays only in proxy memory for the
  duration of the attempt, and the loopback closes on every return path.
- **Direct upstream traffic:** the proxy forwards each exact `/<name>` path
  directly from the launch host to the pinned `https` URL over the host's own
  network with standard TLS verification (never through the hashd server and
  never over a paired runner transport). It refuses inbound protocol upgrades
  (an `Upgrade` header or a `Connection` header naming `upgrade`) on granted
  paths with an explicit HTTP error carrying a Diagnostic without contacting
  upstream, drops inbound `Authorization`, `Proxy-Authorization`, `Cookie`, and
  `X-Hashd-*` headers before attaching the owner's granted header, refuses any
  upstream `3xx` redirect rather than following or passing it through, and
  streams upstream response bodies through unmodified and unscrubbed with no
  JSON-RPC or SSE parsing. When an upstream server answers `401` or `403`
  mid-stage, the proxy drops the upstream headers and body and answers the agent
  with the same status and the sign-in Diagnostic naming the server, its pinned
  URL, and `hashd connector login mcp --destination <url>` (without trying another
  account or retrying), and the stage continues.
- **Structural isolation only (no output scrubbing):** the owner's header value
  lives only in the attempt's proxy memory. hashd does not scrub agent stdout or
  stderr, live stage logs, transcripts, retry reasons, timeline events, upstream
  response bodies, or the proxy's error log for MCP credentials; if an upstream
  server echoes the credential back, it reaches the agent unmodified.
- **Omitted servers:** if the work owner has no usable `mcp` account for that
  pinned URL (or there is no owner in team mode, or the stored account cannot
  be opened), hashd makes no anonymous attempt: the server is dropped from the
  launch (no injected entry and no proxy path), recorded in the attempt's
  `mcp_delivery` metadata with its name, pinned URL, and reason including the
  `hashd connector login mcp --destination <url>` command, and raised as a
  notice to the work owner on the launch's entity (the workstream, or the story
  during planning) with the sign-in command while the stage and its other
  servers continue. Each omitted server's notice stands independently. Granted
  servers are recorded in `mcp_delivery` with `"auth": "owner"` and their
  pinned upstream URL, never the loopback URL, header value, run token, or
  capability.
- **Remote runners:** the same admission, account-matching, omission, notice,
  and proxy rules apply on remote runners. Before an agent launches on a remote
  runner, the runner sends an empty `mcp` request on the assignment credential
  route (`POST /runner/assignments/{id}/credentials`); the server reads the
  assignment's pinned `.mcp.json` itself, opens the work owner's `mcp` accounts,
  raises any omission notices, and returns the granted headers and omissions
  uncached (`Cache-Control: no-store`). The runner holds each header value only
  in the attempt's loopback proxy memory (never journalled, written to stage
  records, or placed in a Diagnostic) and forwards directly to each pinned
  upstream over the runner's own network, so a remote runner must be able to
  reach every owner-authenticated MCP server it uses.
- **Harness native discovery:** the agent harness's own project MCP discovery
  stays on. A harness that reads `.mcp.json` directly from the working tree may
  still see the raw worktree definition without the owner's credential, and the
  harness's own precedence decides how a shared server name is resolved.

### Overview delivery pages and harness qualification

The shared code MCP shim captures one complete `get_architecture` result per
initial `overview` call. `aspects` still selects upstream content; it does not
bound delivery. The result text contains a JSON page with `snapshot`, `offset`,
`next_offset`, `has_more`, `total_content_length`, and `data`. Offsets and total
length count UTF-8 bytes of the original MCP result JSON. Concatenate `data`
in offset order to reconstruct every upstream field, including content
annotations, resources, structured content, and unknown metadata. A page may
split a JSON value, but never a UTF-8 code point. The initial `orientation` is a
supplementary preview of the architectural text, not a replacement for detail.

Continue with only `snapshot` and `offset: next_offset`, until `has_more=false`.
Snapshots are immutable, bound to the shim session and its code-map project,
and retained until session exit without eviction or continuation-count limits.
Interleave snapshots freely. Unknown snapshots, conflicting selections, and
invalid offsets fail explicitly; start a new overview after a session restart.
The existing upstream transport's 10 MiB frame limit remains a hard failure;
there is no claim that paging can recover a result the upstream cannot send.

Each delivered overview frame is at most 4096 UTF-8 bytes **including** MCP
content encoding, nested JSON escaping, paging metadata, JSON-RPC ID/envelope,
and newline. The builder measures actual serialized candidate responses.
If even one code point cannot fit, it refuses delivery explicitly using the
original request ID. If the correlated refusal also exceeds the budget, the
shim terminates the MCP session with an actionable diagnostic rather than
substituting an ID the client cannot correlate with its pending request. This
ceiling is not a prompt limit and does not use `PromptInputLimitChars`.

Harness framing and token accounting are separate from this wire limit.
Decoding the page's single text block cannot increase its UTF-8 byte count;
model-facing wrappers can add bytes/tokens. A four-characters-per-token rule
would not establish safety for escaped, non-ASCII, or adversarial text. The
following evidence inventory was checked on 2026-11-15. **All-harness
qualification is deferred**, independently of the paging implementation,
under the operator's 2026-11-15 ruling (CLQ-753). It is not a completion
condition for this delivery fix. Documented thresholds or an unchanged text
conversion alone do not measure every model-facing wrapper and token counter.
No live model boundary probes were run. This table records evidence and open
qualification work; it does not claim successful qualification of every
registration in `defaults.yaml`.

| Registration | Versioned source or documented evidence | Qualification remaining |
|---|---|---|
| `claude` | Local version `2.1.306`; [official MCP limits](https://code.claude.com/docs/en/mcp#mcp-output-limits-and-warnings) document a 25,000-token default and an independent 50,000-character persistence threshold. Both apply to Claude only. | Measure the harness wrapper and token estimate for the actual encoded boundary page; documentation is not versioned implementation evidence. |
| `codex` | Local version `0.167.1`; [MCP call handling](https://github.com/openai/codex/blob/rust-v0.167.1/codex-rs/core/src/mcp_tool_call.rs) and [serialized-result truncation](https://github.com/openai/codex/blob/rust-v0.167.1/codex-rs/utils/output-truncation/src/lib.rs) distinguish event byte limits from model/history truncation. | Trace the effective model/history budget and its framing; the event byte cap alone is insufficient. |
| `agy` | Registry minimum `1.5.10`; [official ACP changelog, v1.4.0](https://antigravity.google/docs/changelog) introduces `_meta.antigravity.mcpMaxOutputBytes`. | The documented configurable limit does not establish its default or framing; a runtime boundary probe against the installed CLI is still needed. |
| `opencode` | Local version `1.19.5`; [v1.19.5 truncation](https://github.com/anomalyco/opencode/blob/v1.19.5/packages/opencode/src/tool/truncate.ts) checks both 2000 lines and 50 KiB by default. Our page text escapes internal newlines. | Qualify MCP conversion and model wrapper, including effective configuration, rather than treating the generic truncation helper as the whole path. |
| `kimi` | [1.50.0 MCP conversion](https://github.com/MoonshotAI/kimi-cli/blob/1.50.0/src/kimi_cli/soul/toolset.py) budgets content characters; [text conversion](https://github.com/MoonshotAI/kimi-cli/blob/1.50.0/packages/kosong/src/kosong/tooling/mcp.py) retains text. Local executable reports `2.5.2`, so this source does not qualify it. | Inspect the installed version's path and model-facing framing or run a version-recorded boundary probe. |
| `qwen` | [v0.23.4 MCP invocation](https://github.com/QwenLM/qwen-code/blob/v0.23.4/packages/core/src/tools/mcp-tool.ts) uses a 500,000-character per-text-part budget with no line cap. | Qualify the remaining scheduler/model wrapper and token accounting; binary not installed here. |
| `copilot` | [Official command reference](https://docs.github.com/en/copilot/reference/copilot-cli-reference/cli-command-reference#environment-variables) documents a 20,480-byte default for `COPILOT_LARGE_OUTPUT_THRESHOLD_BYTES`. | Establish versioned implementation and framing evidence or run a version-recorded probe; binary not installed here. |

When undertaking the deferred qualification, record the harness version, unmodified
registry launch shape, effective output settings, exact tool response bytes,
and model-facing tool-result bytes and token count. Retrieve the repository-size
fixture through advertised snapshot continuations, compare concatenated data
with the captured result, and verify no file offload, truncation, or overflow at
the boundary. Include escaped controls, non-ASCII text, and a large scalar.
Record harness-added framing separately from the shim frame and demonstrate
both fit that version's applicable byte/character/token budgets. Record results
per registration without treating that future work as a gate for this paging fix.
