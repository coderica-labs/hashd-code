# The watch TUI

`hashd watch` opens hashd's terminal UI — a live cockpit for planning, running, and
merging work. It is a *viewer*: it connects to the running hashd services and
reflects their state; it never starts or restarts them (if the services are down,
`hashd restart` brings them back). Every view updates in real time over the event
stream, so you watch progress rather than re-querying.

This page is the working map — the three views, when to use each, and the keys you
reach for most. For the exhaustive, state-by-state keybinding tables see
[Watch UI Keybindings](#watch-ui-keybindings); for the terms used here, see
[glossary.md](glossary.md).

## Three views

The TUI is a hub and spoke: one Dashboard, two detail views.

```mermaid
flowchart TD
    D["Dashboard<br/>(the hub)"]
    S["Story Detail<br/>shape the work"]
    W["Workstream Detail<br/>drive the work"]
    D -- "Enter / a-i" --> S
    D -- "Enter / 1-9" --> W
    S -- "G launches a run" --> W
    S -- "q" --> D
    W -- "q" --> D
```

`q` moves you back one level — from a detail view to the Dashboard, and from the
Dashboard it quits. (`Esc` steps back too, but the footer always shows `q`.)

## Dashboard — the hub

The home screen. It lists the project's active Stories and Workstreams, each tagged
with its `<stage> / <runtime_status>`, so at a glance you see what is running,
blocked, or waiting on you. Use it to triage: scan for anything `blocked` or
`changes_required`, then drill in. Every Story and Workstream gets a row: when they
don't all fit, each list scrolls on its own. Each list assigns up to nine
shortcut keys in a window centered on its selection, clamped at the top and
bottom. Moving either selection slides only that list's keys. Suggestions and
collapsed children receive no key; header-only Arcs keep a key and open their Arc.

| Key | Action |
|-----|--------|
| `j` / `k` (or arrows) | move the selection in the focused list |
| `Enter` | open the selected Story or Workstream |
| `Tab` / `Shift+Tab` | switch between the Stories and Workstreams lists |
| `1`–`9` | open the Workstream with the displayed key in **Workstream Detail** |
| `a`–`i` | open the Story or Arc with the displayed key in **Story Detail** |
| `p` | open the **Plan** screen |
| `m` | change **autonomy mode** |
| `o` | team mode only: list only your own Stories and Workstreams, or all again |
| `Ctrl+g` | hide or show the graph strip (`[ctrl-g]raphs`), when the terminal has room for it |
| `Ctrl+r` | step the graph strip's window: 1h, 8h, 24h, 7d, 30d, then 1h again |
| `Ctrl+j` | switch project (not while a text entry has focus: there it is the entry's own, the chat composer's newline) |
| `A` · `C` · `/` · `?` | artifacts (view SPEC, view/edit REQS) · chat · command palette · help |
| `q` | quit |

### Switching project

`Ctrl+j`, or **Switch project** in the command palette, lists the first nine
projects you can see, the current one marked `*`; press a project's number to
switch, or `Esc` to stay. From Reports, History, Notifications, Fleet or Plan
the switch opens the chosen project's same screen, over its Dashboard so `Esc`
returns there (Dismissed suggestions over its Plan), carrying no selection, and
History clears that project's unread count; from any other screen, including a
story's or workstream's detail even when the project has the same id, it opens
the chosen project's Dashboard. `Esc`, the current project, or a project that
cannot be opened leaves the screen, the saved project and the event stream as
they were, a refusal shown with its Diagnostic. Under each project is its activity from
`GET /projects/{name}/activity`, read for every listed project at once:
`needs you`, `running` and `failed`, zeros shown as zeros, with any warning the
server sent beside them in full. A project whose activity cannot be read says
`activity unavailable` above the server's Diagnostic, so an unknown never reads
as zero. Choosing never waits on these reads, and a project whose read failed
is chosen like any other. A project list that cannot be read is reported with
its Diagnostic and no list opens. A TUI opened on a selected server offers only
the project it was opened on, so there is nothing to switch to.

### Graph strip

When the terminal has room, a shallow strip of three compact panels sits above the lists — **Tokens**, **Stories**, then **Activity**. Each panel is a title line over its figures, drawn at the width and height the strip gives it; the lists stay the Dashboard's main content. As the terminal narrows, the strip drops the panels that no longer fit, Activity first and then Stories; Tokens stays while the terminal holds its own minimum width, and below that the strip is hidden whole. The owner filter (`o`) changes no panel.

The panels share one window, 24 hours to start. `Ctrl+r` steps all three through 1h, 8h, 24h, 7d and 30d for the rest of the session, and each names the window on its own title line (`Tokens · last 7d`). The key is listed under `?`, not in the footer, which has no room for it.

The two history panels draw a filled Braille plot: each value lights every dot row from the baseline up to its own level, so the series reads as a mass rather than a line of scattered dots. Traces that share a scale stack, bottom trace first, so the top edge is the running total; Tokens instead mirrors its two traces about a centre line, each on its own scale, as described below. The legend beside a plot names each trace's colour.

**Tokens** — the project's uncached input and output tokens over the strip's window, from `GET /reports/series` at that range. Each read sends the plot's width in dot columns as `buckets`, and the server picks the finest bucket width that gives every bucket a dot column of its own, so a wider terminal shows a finer day; a resize that changes the fit reads again. The plot is mirrored about a centre line: output stands up from it and input hangs down from it, each on its own scale, beside a legend of `out` and `in` window totals. The number in each half's outer corner is that half's largest bucket, the value its outermost dot row stands for. The figures count every agent call of the project in the window, calls with no workstream included, and a token counter a call did not report counts as 0. The input half is uncached input, the input served neither from nor to a cache, and the output half is the raw output counter. On a real day fresh input is a fraction of a percent of output, which is why input has a half and a scale of its own: on output's scale it would be a hairline.

**Stories** — the historical peak number of distinct stories running at one instant, as the workstream list's Running counts them, per block over the strip's window, from `GET /reports/active-stories` at that range with the plot's dot columns as `buckets`, as the Tokens panel reads. Merges, resolves, provisioning and PR creation count as running; waiting on a person, a pause or idle does not. The server owns the window, the bucket width it fits to the plot, the dense zero-filled buckets and the coverage counters; the panel draws each returned bucket exactly as returned, oldest at the left, beside a legend laid out like the Tokens panel's: `max`, the window's most stories at once and the value the plot's top dot row stands for; `total`, the distinct stories the window touched; and `now`, the stories whose workstreams the list reports Running at the read. `now` comes from the server's own derivation of the list's `running` status rather than from the history, which cannot tell a stage running now from a run that died without recording its end; it is null, and its row left out, when that derivation cannot answer.

This is history, not a status board. It is not a current count of stories, a count by status, starts or completions per day, or a count of merges. A block whose peak is 0 is a stretch in which no running work was counted; a 0 beside a nonzero coverage count is incomplete history rather than a quiet stretch. A workstream the rows link to no story is excluded from the count and reported as excluded coverage, a stretch of work nothing closed — a stage running now, or a run that died without recording its end — is in no bucket and counted as an interval with no end, and the history of a deleted workstream is not recoverable.

**Activity** — each recorded activity's share of the project's agent time and tokens over the strip's window, from `GET /cost?scope=project&by_stage=true`: the same figures as the Web Reports page gives that window, folded into the activity groups its By stage table shows. There is no time axis — each row covers the whole window:

| Column | Meaning |
|--------|---------|
| Stage | the recorded activity, or `unassigned` for the calls whose stage the server did not record |
| Time | a meter of its share of the window's recorded agent time |
| Tokens | a meter of its share of the window's normalized tokens, cache included |

Each share is a meter rather than a number: a filled portion in the column's own colour, which the column label carries too, over a dim track the width of the whole meter, so the rows are read against each other at a glance. A share that cannot be stated is drawn as a dotted groove instead of a bar — either no call of that row reported the figure, or the window's own total is unknown or 0. `?` gives every row whole, with both shares to a tenth of a percent (`unknown`, `unavailable` and `<0.1%` spelled out there) and the coverage counts behind them.

The stage column is as wide as the longest name it shows and no narrower than its own floor. A name that does not fit keeps its start and its end with the middle elided, because the recorded names that collide do so at their starts — `implement` and `implement_resume`, `review` and `review_resume` — and `?` gives them whole. Rows run by recorded time descending, then the activities whose time no call reported. `unassigned` takes its place by its own recorded time like any other row, and sorts after a named activity only where the two tie. The figures count every agent call of the project in the window, planning calls and calls with no workstream included. Time is recorded agent execution time, not test subprocess wall time, so calls that ran side by side add up.

Hovering a plot puts the stretch of time under the pointer and its figures on the panel's title line. The rightmost bucket is drawn faint while the window's end falls inside it, since it has had only part of its time, and each plot's top-right corner says `now` where nothing is drawn there.

Each workstream row carries an activity line: eight Braille cells of its tokens (uncached input plus output, as the project Tokens panel counts them) over the strip's window, from `GET /reports/workstream-series`, read with the panels and on the same terms. Each line is on its own scale, so it shows when a workstream worked, not how much beside another; a workstream with no call in the window shows its baseline, and the lines are blank while the strip is not shown.

Every panel shows a loading state until its first read, an empty state when its window counted nothing — `no agent calls in the last 24 hours`, `no story running in the last 24 hours`, `no agent calls in the last 24 hours`, each naming the window shown — and an unavailable state with the reason when a read fails; for Activity, a server too old to group the window by activity is one of those reasons. They read when the strip is shown (on opening the Dashboard, with `Ctrl+g` or `Ctrl+r`, when room returns, and on returning to the Dashboard), after the event stream reconnects, and every 30 seconds while shown. None reads while graphs are hidden, the terminal has no room for them, another screen or dialog is on top, or the event stream is disconnected.

When the read shown carries notes, that panel's title line shows a marker and `?` lists them in full under the panel's name. Tokens notes a token-semantics warning, and the workstreams whose calls could not be read — the one case where its totals leave whole workstreams' calls out; its third note, calls whose timestamp could not be read, belongs to an unbounded window and so never reaches a bounded read. Stories carries no warning field, so its marker means a coverage count: intervals with no recorded end, or workstreams with counted work and no linked story. Activity notes a token-semantics warning, calls whose timestamp could not be read or was zone-less and read as UTC, and the calls whose agent time or token terms the window's own totals are missing, since those totals are what every share divides by. `?` also lists Activity's rows whole, since a shallow strip can cut them, and the full reason while a panel is unavailable. A panel too narrow for its figures says in one line how many cells they need. A panel with no room for its body (zero or fewer cells wide or tall below its title line) draws nothing there.

The strip carries its own control: `[ctrl-g]raphs`, at the right of the status line under the header. Clicking it does what `Ctrl+g` does — hide or show the strip for the rest of the session. The footer has no entry for it. The strip and its control remain available while Tokens fits and the terminal is tall enough for the strip: on a terminal too short for it, or too narrow for Tokens, both hide; when room returns, the control reappears and the strip comes back unless you hid it with `Ctrl+g`.

## Story Detail — shape the work

Open a Story (`a`–`i`) when you are working on *what* a change should do, before it
becomes code — grooming a Story, or intervening while it is being planned.

| Key | Action |
|-----|--------|
| `A` | **approve** the story (`draft → approved`) so it can run |
| `E` | AI-edit the story |
| `e` · `d` · `D` | edit · delete · descope an acceptance criterion |
| `a` | answer the planner's pending questions |
| `G` | **Go** — create a Workstream and start the run |
| `R` · `X` | retry · close the story |
| `v` | view the full story |

Once you press `G`, the work moves to Workstream Detail.

When outbound tracker notes fail or are left unconfirmed, Story Detail (and the Arc proposal workspace when a proposal holds the story) shows a **Tracker notes** section with each outstanding note's destination, failure reason, structured diagnostic, and complete text. Navigate to a note's **Copy**, **Retry** or **Dismiss** button with `Tab` / `Shift+Tab` and press `Enter` (or click) without any extra keybinding; each acts on that one note only, never on its siblings on the same tracker item. **Copy** copies the exact original note body through the shared terminal/tmux clipboard. **Retry** (shown only when the server offers `retry_story_notes`, which it withholds while a retry for the story is running) asks the server to check the tracker first and post the original note only when the tracker confirms it is absent: a note already present is resolved without a second post, and a note whose check is inconclusive or whose post fails or stays unconfirmed remains listed with its current reason. The toast reports only that the retry was accepted, or the refusal's full diagnostic; the note stays listed until the server records its outcome and the view refreshes. **Dismiss** (shown only when the server offers `dismiss_story_notes`) clears only that note in hashd without posting to any tracker. Check any note marked **unconfirmed** on its tracker before reposting by hand, because it may already be present there.

## Workstream Detail — drive the work

Open a Workstream (`1`–`9`) to monitor and steer one in-flight branch through
implementation, review, and merge. The footer is **state-aware** — it offers exactly
the verbs that are legal at the current stage, so you are never shown an impossible
action.

| Key | Action |
|-----|--------|
| `G` · `!` | run the workstream (or retry) · run anyway |
| `A` · `r` | **approve** · **reject** at the human review gate |
| `R` · `N` | reset (redo from baseline) · replan (rewind commit picked on the dialog's list, optional instruction for the planner) |
| `a` | answer a clarification the agent raised |
| `d` `l` `L` `v` `t` | diff · log · transcript · review · timeline |
| `m` · `P` | **merge** · create a PR at `ready_to_merge` |
| `i` | AI-resolve merge conflicts |
| `+` `e` `X` | add commit · edit · close |
| `z` | **pause**: the run stops at its next stop point (see [Pause](#pause)) |

> **Approve is `A` (capital).** Lowercase `a` answers a clarification — they are
> different keys, in both Story and Workstream Detail.

`L` opens the story transcript at its newest entries. Scrolling near either
edge loads the next page while keeping your place; `k` before the first entry
and `j` after the last do the same. The load-older and load-newer lines are also
clickable. The view keeps at most 200 entries and fetches discarded pages again
when you return to them. New entries follow while you are at the bottom;
otherwise an “N new entries” control takes you to the newest page. Opening an
entry fetches its complete evidence, and Back returns to your window and place.
Large agent bodies and test results sit behind that link, with their recorded
outcome and stored size in the list. Human decisions and stop errors remain
visible. If recorded history or log-retirement facts change, the view starts
at the newest page and says so.

Across the top sits the graph area: the run rail over the activity strip. The
rail places the runner on the phases of a run -- the micro-commit cycle (plan,
implement, test, review), the legs after it (merge gate, final review) and the
merge -- with done segments solid, the current one in its runtime's tone
(running, stalled or failed), the rest faint. A workstream whose PR is open
stands at the merge, waiting; only a merged one is done throughout.

A phase is one or more stages. No stage is dropped: a short stage is
folded into the phase whose work it begins or finishes, and the caption still
names the stage itself, so a commit that fails reads `commit · failed` on a red
review segment. The server owns the grouping (`runflow.RunnerStagePhases`, sent
as `phases` on `GET /reports/story-stages`); the rail and the Gantt draw
it.

| Phase | Stages | Folded in because |
|---|---|---|
| provision | `resolve_base_sha`, `worktree_create`, `setup_hook`, `baseline_tests`, `plan_generate` | provisioning's steps, which ready the worktree and seed the plan before the first micro-commit. The Gantt draws them on their own row, first, all but `plan_generate`: provisioning finishes it by making the workstream active, which records no end of the stage. The rail, which begins at plan, does not place them |
| plan | `breakdown`, `preflight`, `select`, `clarification_check`, `concern_triage` | breakdown makes or re-makes the plan; the others pick the next micro-commit and check it can start, and take no time of their own |
| implement | `implement` | |
| test | `test`, `adjudicate` | adjudication rules on the test result |
| review | `review`, `qa_gate`, `commit` | the QA gate signs off the review (tests green, change approved), and the commit records what it signed off; both take seconds |
| merge gate | `merge_gate` | |
| final review | `final_review` | |
| merge | `acquire_lock`, `checkout`, `pre_merge_tests`, `conflict_resolution`, `merge_attempt`, `post_rebase_test`, `push_branch`, `create_pr`, `await_pr_approval`, `pr_merge`, `finalize`, and the whole stages `merge_begin`, `merge_check_pr_open`, `merge_push_for_pr`, `merge_rebase_pr_branch`, `merge_resume`, `merge_push_branch`, `merge_sync_local_main`, `merge_local`, `merge_approved`, `merge_record_external`, `merge_ready_reconcile`, `merge_archive`, `resolve_attempt`, `resolve_recover`, `resolve_rollback`, `pr_create_push`, `pr_create_publish` | the merge workflow's steps, and the whole stages a merge, an AI conflict resolve and a PR creation run on the runner. The rail places a workstream here by its status alone -- `ready_to_merge`, `pr_open` or `pr_approved` waiting, `merging` running -- since a merge step a finished merge left behind must not place a workstream that has moved on. The Gantt draws a bar for every merge step except `await_pr_approval`, which is a wait on the forge, not work, and for every whole stage, from its command's reservation to the consumption of its result, a stretch that encloses the merge steps the stage runs |

The caption under the rail names the recorded substage, how long it has stood
and the commit in hand, wrapping as needed. The story's criteria counts show
under the title in the Status panel (`Criteria: 12 · 11 non-goals (1 descoped) [c]`).
The strip is the dashboard's Tokens figure for this
workstream over its life, from `GET /reports/workstream-series?workstream=`,
beside the story's start and elapsed time and the agent calls. Start and elapsed
are the story's lifecycle clock from its read (`started_at`, `ended_at`,
`terminal`): its first planning start, then elapsed to now while it is
unfinished and fixed at its end once both are recorded. With no recorded start,
or a finished story with no recorded end, they read `—`; nothing stands in for
them. The area's control, `[ctrl-g]raphs`, sits at the right of the header,
as the dashboard's does. `Ctrl+g` opens the graphs menu: `g` hides or shows
the area for the session, as it hides the dashboard's strip, `t` switches the
Timeline to the stage Gantt, and `u` opens Reports. The area gives way on a
screen under 32 rows. `c` (in the footer) opens the story's criteria card
read-only.

The Timeline panel has two views: the event list, and a stage Gantt (`Ctrl+g t`) with a
row per phase that ran, in the run's order, and a bar per visit -- the stages of
a phase that run back to back, or inside one another as a merge's steps run
inside their whole stage, are one visit, and the row's `×N` counts visits --
from `GET /reports/story-stages?story=` for the workstream's story (a story has
one workstream). Historical coverage is best effort: a story with native stage
records uses those records, so its chart can begin later than its story clock;
older stories without native records use reconstructed event history.
The stage the history leaves open is shaded to
the read and footnoted, since the history cannot tell a stage running now from a
run that died without recording its end; an attempt a later run broke off is
shaded up to that run's start, which proves it over but not when it stopped, and
a whole stage never consumed is shaded up to the next whole stage's reservation
or run's start, whichever comes first. An attempt known stopped with no recorded
end and nothing later to bound it (`over_by` null) is a `╎` mark where it
started, footnoted: no bar, nothing drawn to now, and never the open stage. A
recorded step inside a shaded stage is drawn solid. The
strip is re-read every 30 seconds while the screen is on top; the stages follow
the screen's event-driven refreshes and the criteria line follows story events,
as all entity state does. The open bar and the rail's clock are drawn against
the time of drawing, so they move between reads. A workstream older than
366 days shows its last 366 days, and its call count says `/366d`.

Micro-commits show their status as a glyph: `✓` done, `⟳` in hand, `▪` to come.

### Pause

`z` asks the run to stop at its next stop point. It asks for a one-line reason
(Enter sends it, Esc cancels and sends nothing), and the reason is shown with
the request in the status box. The footer offers `z` only while the server
offers the pause.

- A run in the middle of a step finishes it first: the status box reads
  `pausing…` until the run reaches its stop point. There it stops, and the
  story waits for you; Go starts it again from where it stopped.
- On a story where nothing runs the answer is "Already paused." and nothing is
  recorded. A request withholds no key.

### Rejection draft

`r` opens human guidance first, then forge findings, then internal findings. Guidance
stays visible and supports `@` context. Forge findings are included and expanded
by default when fetched; internal findings are included and collapsed. Each source
header shows its loaded count/types and inclusion; edits are marked separately
from the loaded summary. Fetching, a successful empty result, no PR, and fetch
failure/unavailability have distinct statuses. A failed forge fetch must be retried
or explicitly excluded before submission.

`Ctrl+S` (or `Ctrl+Enter`) submits, `Ctrl+L` clears guidance, and `Esc` cancels.
Use `Tab` / `Shift+Tab` to move between guidance, inclusion checkboxes, source headers
and the expanded editor. The chevrons expand/collapse on click too; `Space` toggles a
focused checkbox. On a source header: `Enter` expands/collapses, `Space` includes/excludes,
`r` restores its loaded text, and `f` retries a failed fetch. The shortcut hint
shows the actions available at the current focus. Only one findings editor opens
at a time; switching, resizing, and submission failures preserve edits and choices.
Bordered editors highlight Markdown source. The shared shortcut footer stays at the
screen bottom with a blank row above it. Larger terminals provide more editing space;
small ones scroll the findings while keeping guidance and shortcuts visible.
Non-FIX gates keep guidance-only rejection.

### Diff and Plan sub-surfaces

- **Diff** (`d` from a Workstream): `s` side-by-side, `f` fullscreen, `I` the
  **Lineage** view — trace a selected line back through the provenance chain (see
  [provenance.md](provenance.md)) — and `h` / `space` to select hunks.
- **Plan** (`p` from the Dashboard): `d` discover suggestions from `REQS.md`,
  `1`–`9` to pick a suggestion and turn it into a Story, `s` new story, `b` new bug,
  `i` import tracker items as suggestions (shown when a connector is a story
  source), `t` tech tree.

## A typical journey

1. `hashd watch` → land on the **Dashboard**.
2. `p` → run discovery, pick a suggestion (`1`–`9`) to start a Story.
3. `a`–`i` → open **Story Detail**, review the acceptance criteria, `A` to accept,
   `G` to launch.
4. The view becomes **Workstream Detail**; watch implement → test → review run.
5. At the human gate, `A` to approve (or `r` / `R` / `N`).
6. At `ready_to_merge`, `m` to merge — or `P` for a PR.
7. `q` back to the **Dashboard** for the next piece of work.

The footer always shows the keys that are live right now, and this page covers the
common path. For the complete, state-by-state tables, see
[Watch UI Keybindings](#watch-ui-keybindings).

## Watch UI Keybindings

The `hashd watch` TUI provides context-sensitive keybindings based on workstream status.
Every screen's footer ends the same way, after a `|`: `/` (command palette), `?` (help)
and `q` (back, or quit on the first screen).
Before it, Workstream Detail and Story Detail list what moves the story on now (Create PR, then Merge), what
sends it back or changes it, the views, and last what is rarely pressed.
A footer too crowded for its line drops the screen's own keys from the end, never these.

### Dashboard

| Key | Action |
|-----|--------|
| `j` / `k` (or arrows) | Move the selection in the focused list |
| `Enter` | Open the selected Story or Workstream |
| `Tab` / `Shift+Tab` | Switch between the Stories and Workstreams lists |
| `1-9` | Open the workstream with the displayed key |
| `a-i` | Open the story or Arc with the displayed key |
| `p` | Open plan screen |
| `m` | Change autonomy mode (supervised/gatekeeper/autonomous) |
| `o` | Team mode only: list only your own stories and workstreams, or all again |
| `Ctrl+g` | Hide or show the graph strip (`[ctrl-g]raphs`), when the terminal has room for it |
| `Ctrl+r` | Step the graph strip's window: 1h, 8h, 24h, 7d, 30d, then 1h again |
| `/` | Command palette |
| `?` | Help |
| `q` | Quit |

### Workstream Detail View

Available on any workstream detail screen:

| Key | Action |
|-----|--------|
| `G` | Go - run workstream |
| `a` | Answer pending clarifications (bundle modal -- one answer applies to all) |
| `c` | Open the story's criteria card (read-only) |
| `Ctrl+g` | Graphs menu: `g` hide or show the run rail and activity strip, `t` switch the Timeline between the event list and the stage Gantt, `u` open Reports |
| `d` | View diff |
| `l` | View log |
| `1` | Toggle status section |
| `2` | Toggle commits section |
| `3` | Toggle timeline section |

Each failure or notice record in the Workstream and Story Detail views says when it was made, in the same form as `hashd show`: relative while it is under a day old, then its date, with the year only when it is not the current year, followed by its exact time in this machine's zone. When the server's clock runs ahead of this machine's by more than a minute, only the exact time shows.

### Diff Mode

When the diff panel is active (`d`):

| Key | Action |
|-----|--------|
| `s` | Toggle side-by-side / unified view |
| `I` | Toggle lineage view |
| `f` | Toggle fullscreen (hides left column) |
| `Enter` | Show lineage detail for selected line (lineage view) |

### Stage: awaiting_human_review

| Key | Action |
|-----|--------|
| `a` | Approve changes, continue to next micro-commit |
| `r` | Reject with feedback, iterate on current commit |
| `R` | Reset -- keep the plan, redo the implementation from the baseline |
| `N` | Re-plan -- open the replan dialog: pick the rewind commit on the list (everything above it is kept, it and everything after is discarded), optionally add an instruction for the planner |

### Stage: ready_to_merge / final_review_with_concerns

| Key | Action |
|-----|--------|
| `m` | Merge directly to main (default) |
| `P` | Create PR/MR (for external review) |
| `r` | Reject with feedback |
| `e` | Edit pending microcommit |
| `+` | Add new micro-commit to plan |

When `merge_mode: pr` is set in config.yaml, `P` (create PR) and `m` (merge PR) swap roles -- `P` appears when no PR exists, `m` appears once a PR is created.

**Note:** `final_review_with_concerns` has the same bindings as `ready_to_merge`. The difference is informational - the AI final review flagged concerns. The Details panel shows these concerns; review them before proceeding.

**Note:** `+` (add micro-commit) is also available in active and implementing states when the workstream is idle.

### Stage: merge_conflicts

| Key | Action |
|-----|--------|
| `m` | Merge |
| `i` | AI-resolve conflicts |
| `R` | Reset workstream |

At `merge_conflicts`, Merge is the retry after the conflict has been fixed by hand.

### Stage: pr_open / pr_approved

| Key | Action |
|-----|--------|
| `r` | Reject - opens loaded findings editors with separate human guidance |
| `o` | Open PR in browser |
| `a` | Merge PR |

The `[r] reject` action loads the server's latest applicable internal findings
(included) and available open forge findings (included and expanded in the TUI). The operator can edit,
exclude, or restore either source and add separate, authoritative guidance.
Submission sends that exact draft as a complete findings override. The server
preserves the PR, appends one FIX, and resumes the existing run loop. Refusal
keeps the draft open. Web uses the same selection semantics on a dedicated
rejection page; Telegram provides view, exclude/restore, guidance, submit, and
cancel controls. Viewing is never inclusion.

### Plan Screen

| Key | Action |
|-----|--------|
| `s` | Create new story |
| `b` | Create new bug |
| `d` | Run discovery from REQS.md |
| `i` | Import tracker items as suggestions (only while a story source is available; otherwise a tip under Quick Actions suggests connecting a tracker in Connectors settings) |
| `1-9` | Create story from suggestion |
| `Esc` | Back to dashboard |

While a discovery runs, whether it was started with `d` here or elsewhere, the
suggestions list shows "Discovery in progress" instead of the `d` invitation.
When the run ends, the list shows the new suggestions. A run that found none or
failed is reported by the Last Discovery line under the list.

The import picker offers only story sources the server reports available, and
preselects the only one; when another story source is not set up, a single
"More connectors available" line points to where connectors are set up instead
of naming unconfigured connectors or their reasons. It opens on the chosen
story source's default listing -- its
declared default filters are shown, filled in and editable -- and lists at
once; search text and filters narrow it, and `Alt+M` fills in the filters for
your own open work. Under each title the list shows the item's type, state,
assignee and last change as far as the tracker gives them, and where the
tracker offers more than one order, a control above the list picks it.
`Enter` opens the item under the list, as planning reads it, with its files
beside it in the same menu; `Space` selects the highlighted item, or the open
one while its text has focus (selection survives paging and searches).
`Alt+I` or `Ctrl+Enter` imports the selection and lists each item's outcome,
and `Esc` goes back. Items
already imported in the project are shown with the record that imports them
and cannot be selected. Reaching the last row loads the next page.

### Story Detail Screen

| Key | Action |
|-----|--------|
| `A` | Approve story (Shift+A, draft -> approved) |
| `a` | Answer open questions |
| `S` | Split: decide the split proposed for the story, or take the one the planner recommends |
| `i` / `u` | Assign the story to yourself / unassign it |
| `E` | Edit story with AI (Shift+E) |
| `e` | Edit selected acceptance criterion |
| `d` | Delete selected criterion |
| `D` | Descope selected criterion (Shift+D, moves to descoped list) |
| `G` | Create workstream and run (Shift+G) |
| `C` | Open pair programmer chat (Shift+C) |
| `t` | Tracker: open, unlink or link the story's tracker story |
| `X` | Close/abandon story (Shift+X) |
| `v` | View full story markdown |
| `Esc` | Back to dashboard |

### Global Keybindings (all screens)

| Key | Action |
|-----|--------|
| `?` | Show help (context-aware shortcuts) |
| `/` | Open command palette |
| `Ctrl+t` | Toggle dark/light theme |
| `Ctrl+s` | Save screenshot |
| `Ctrl+j` | Switch project (not while a text entry has focus) |
| `1-9` | Open the workstream with the displayed key (dashboard) |
| `a-i` | Open the story or Arc with the displayed key (dashboard) |
| `p` | Open plan screen (dashboard) |
| `q` | Back / Quit |
| `Esc` | Back to previous screen |

---

## Story scope operations

In Story Detail the criteria list is the story's whole scope, drawn as the
Web story page's criteria card: active criteria (`✓`, success-toned, over
muted text), then `⊘ NON-GOALS · N`, which counts every exclusion once and
names the descoped among them (`⊘ NON-GOALS · 7 (2 descoped)`). Under it come
the hand-written non-goals, each a faint `⊘` over muted text, not struck,
since a non-goal is a constraint in force; then the descoped criteria, each a
faint `⊘` and a faint `descoped` label over faint, struck-through text. The
heading is skipped by the cursor. Criteria keys act on active criteria only: both
descoped entries and hand-written non-goals under Non-Goals are read-only. Enter
expands or collapses a long row.

| Selection | Key | Action |
|-----------|-----|--------|
| Active criterion | `D` | Descope (with confirmation; on a draft, returns its REQS prose directly) |
| Active criterion | `e` | Edit |
| Active criterion | `d` | Delete |

See the [scope lifecycle](../WF.md#story-scope-management).

### Manual split and shared delivery

Splitting criteria into a new story has no key of its own: choose **split
criteria…** from the command palette (`/`). It is listed only while the server
offers the story's `split` action, and not while a split is already being
prepared; a withheld split refuses with the server's reason.

The split asks three things in turn, and `Esc` on any of them sends nothing:

1. the 1-based positions of the criteria the new story takes (`2,3`), with the
   active criteria listed by position;
2. the new story's title;
3. its **shared delivery branch**, optional. A branch you enter is always the
   split's own selection, whether or not the project suggests feature branches,
   and it takes precedence over the delivery target the story already carries.
   Left empty, the split delivers to that target. Only when the story carries
   no target, the field starts with the server's suggested feature branch: submit
   it, edit it, or clear it to split without a shared branch. Nothing is chosen
   for you, and the workstream base branch is never taken as the target.

   The branch is asked only while the server offers `preview_split_delivery`.
   While it is withheld (another delivery preview of the story is running, say),
   a story carrying a delivery target is refused with the server's reason, and
   any other story is split without a shared branch, with that reason shown.

With no branch, the split is sent as it always was. With one, the server first
previews it for exactly the positions and title given, and the preview is shown
whole in a scrollable review: the narrowed original, the new story, the
repository each would run in, the tip of each branch that is reused and the
verified integration branch each missing one would be created from. A preview
recorded for other inputs is refused. When any repository lacks the branch, one
confirmation (`y`/`n`) covers creating it on every such repository, an inherited
target included; when every repository has it, nothing needs confirming, and `a`
in the review applies the split while `Esc` sends nothing.
After confirmation each missing branch is created, and the split is sent, with
the selected branch as its `base` (an inherited target is not sent), only once
every creation is verified. Progress and each outcome show as notices while you
keep working.

Declining, or any failed or incomplete preview or creation, leaves the split
unapplied and never falls back to an ordinary split; failures are shown whole,
every diagnostic in order. Branches already created stay on their origin:
choose **split criteria…** again to preview afresh, which finds them reused and
creates only what is still missing.

Just before the split is sent, the story is read again. If its criteria are no
longer the ones the positions were chosen from, or, when no branch was selected
for the split, its delivery target is no longer the one reviewed, nothing is
split and you are asked to split again and review afresh. Nothing is sent once
you have left the story, and no review or failure of it opens over the screen
you went to; the split always applies in the project it was reviewed in.

When the split request's answer is lost (the server became unreachable or
failed after accepting it), the split may have been applied: it is reported as
**not confirmed**, with the failure's own text, and the story is read again.
Check the refreshed criteria before splitting again, since positions name the
criteria as they stand now.

### Arc approval and shared delivery

Approving a ready Arc proposal is still the proposal review's `A`: its
confirmation shows the proposal and the server's note on what approval does,
word for word. Confirming (`y`) asks one more thing, the **shared delivery
branch** for the Arc's children, and it works like the manual split's branch
entry above. A branch you enter is the approval's own choice and takes
precedence over the delivery target the story carries. Left empty, the approval
delivers to that target. Only when the story carries no target, the field starts
with the server's suggested feature branch. `Esc` sends nothing. With no branch,
the approval is sent as it always was.

The branch is asked only while the server offers `preview_split_delivery`.
While it is withheld (another delivery preview of the story is running, say),
a story carrying a delivery target is refused with the server's reason, and
any other story is approved without a shared branch, with that reason shown.

With a branch, the server previews it for the proposal the confirmation
showed, named by the execution that stored it. The review lists every proposed
child by its proposal key with the repository it would run in, and each
repository's reused tip or the integration branch a missing branch would be
created from. Confirmation, creation, failures and notices are the same as the
split's. The approval is sent only after every creation is verified, with the
entered branch as its `base` (an inherited target is not sent).

Just before any ready approval is sent, with a branch or without, the story is
read again. If the proposal under review was replaced (a revision stored a new
one, say), the approval is no longer offered as you confirmed it (its note
changed, say), or an inherited target changed, nothing is sent. Approve again
to review afresh.

An application that stopped is retried through the same `A`, labelled
**Retry applying proposal**. The retry asks for no branch and sends no `base`:
the server applies the delivery the approval recorded.

### Breakdown answers and shared delivery

A pending breakdown proposal is answered with `a`, like any other question.
Use Story Detail for the story, or Workstream Detail for its workstream. The
answer form shows the proposal beside any other questions. When the answer you
submit decides that proposal, the screen asks for the **shared delivery
branch** before it sends the answer. The entry works like the manual split's
entry above, and it is asked only while the story's read offers
`preview_split_delivery`. In Workstream Detail the branch is asked only when a
fresh snapshot shows that the server routes the answer to the linked story
(`answer_routes_to_story`). If the server no longer routes it there (the
proposal was decided while the form was open), the answer is not sent: it was
written for that proposal, not for the workstream's other questions. A routing
read that fails is shown whole, and nothing is sent. When the row is withheld (another delivery preview of
the story is running, say), no branch is asked: a story carrying a delivery
target still has that target previewed, since an applying answer would
deliver to it, and any other story's answer is sent without a branch.
Recovery answers, such as **Finish split scope**, never ask for a branch.

The screen does not interpret the answer. With a branch, the server previews
the delivery for the proposal the form showed and for your answer exactly as
written:

- **An answer that applies nothing.** If the server reads the answer as a
  rejection, a revision or a request for an Arc, the answer is sent without a
  branch and nothing is created. This holds when the branch was the story's
  delivery target or the suggestion the field started with, submitted
  unchanged. The server reads the answer before it refuses a running preview,
  so this holds while the row is withheld too. The story is still read again
  first, as below.
- **A branch you typed.** If you typed a branch, the server's refusal is shown
  whole and nothing is sent.
- **Any other preview failure.** The answer is stopped. It is never sent
  without its delivery.

Otherwise the review, the single confirmation for missing branches, creation
and failures are the same as the split's.

Answering a proposal and creating a branch are separate permissions. Confirming
the branch only creates the branch. It does not answer the proposal, and the
answer's own admission is still the server's.

Before the answer is sent, with a readied branch, with none, or after the
server read it as applying nothing, the story is read again. If that proposal
is no longer the pending one (a revision stored another while the branch entry
was open, say), nothing is sent. Nothing is sent either if a readied answer's
inherited delivery target, or the absence of one, has changed. The answer
still goes through the route you answered from. The workstream route keeps a held workstream's hold. The only
addition to the request is `base`, set to the entered branch. An inherited
target is not sent.

Cancelling before the answer is submitted (`Esc` on the branch entry,
declining creation, or leaving the screen) sends nothing and leaves the
proposal pending and answerable with `a`. When the answer is stopped before
submission for any other reason (a preview failure, or a re-read showing the
proposal answered or replaced), nothing is submitted either, but read the
current questions again before answering: the proposal may no longer be
pending. Branches that were already created stay, and they are previewed as
reused next time. `a` is refused from the moment the answer is submitted until
its request settles, the routing read and the delivery included.

A submitted answer whose request fails may already have been applied, in whole
or in part. Its Diagnostic is shown whole in a scrollable view, every recovery
step in order; follow it rather than answering again (an accepted proposal
whose REQS write failed, for example, says how to finish it). Most breakdown decisions start no story edit: applying and rejecting
finish in the request, a revision starts a plan split and an Arc-shaped yes
requests an Arc. After those, the screen is read again and its controls stay
available. When the answer resumes the story edit, as a rejection does when it
clears a deferred edit's last blocker, Story Detail waits for that edit, as it
does for any answer that starts one.

## Document inspection and editing

The TUI's read-only SPEC viewer can open server-resolved file references at the
SPEC revision and follow heading anchors. Esc cancels a pending read and returns
to the original SPEC; Esc there closes the viewer. Directories, further repository
links and unavailable inline content are reported without acquiring an edit lock.

TUI REQS and SPEC editing reuses the managed-document editor, which takes no
lock: Save waits for the document lock (naming who holds it; esc goes back to
editing and sends nothing), then merges the draft with changes made since it
was opened, holds the editor read-only until the save answers, adopts the saved
document, and on overlapping edits keeps the draft and its base and says the overlap
needs resolving (not offered in the editors yet). File views
in TUI/Web recognize configured REQS/SPEC paths and offer an explicit route to
the current protected document; historical content stays read-only. The editor
reloads the configured document rather than saving a viewed historical revision.
REQS defines requirements and retains WIP protection; SPEC saves document the
implemented system without changing requirements or story acceptance criteria.

## Tracker watches

Open **Settings** from the Dashboard (`s`, or `/` command palette → Settings) and
select a story-source connector under **Connectors → Tracker watches (yours)**
with `Enter` to open the **Tracker watch** modal.

Under **Turn on with**, choose the filter form for the watch:

- **The watch as it stands** — keep the filter already in force.
- **Declared filters** — enter values for the connector's declared filter fields.
- **The watch default** / native query — offered when the connector declares them.

For a declared filter whose connector provides a live choice source (`list_source`),
move with `Tab` / `Shift+Tab` to its **Choose from tracker** button and press
`Enter` (or click) to request fresh choices from the tracker. Opening the watch
editor does not fetch choices on its own.

- In the choice picker, move with the arrow keys and press `Enter` to select a
  value, or `Esc` to cancel without changing unsaved input.
- On a single-value filter, selecting replaces the editable input so you can edit
  the value further.
- On a multiple-value filter, selecting appends a separate editable line without
  losing typed or previously picked entries. Request choices again to append more
  values, or edit and add lines directly in the field.
- Declared filters without a choice source, watch defaults, and native queries
  remain direct entry.
- If the tracker returns no choices, the screen reports that empty result
  separately from a failure; if the lookup fails, the full server diagnostic
  (including its body and ordered help steps) appears inline. In both cases, and
  after cancelling the picker, unsaved input is preserved and you can continue
  entering values manually.

Press `Ctrl+r` to preview the chosen filter, `Ctrl+o` to turn the watch on with
it, `Ctrl+n` to turn the watch off, or `Esc` to close.

## Project config: connector settings

Open **Settings** and select **Configuration: browse and edit every key** to
open **Project config**. Each connector's configuration section is listed as
`<section> — enter a setting (connector)`; press `Enter` on it to edit a setting
within that section. Stored connector values are not loaded, and the value field
stays masked.

1. Type the setting key. When the connector declares a live choice source
   (`list_source`) for that key, a **Choose from tracker** button appears.
   Changing the key never fetches choices on its own.
2. Move to **Choose from tracker** with `Tab` and press `Enter` (or click) to
   request fresh choices from the tracker, read with your account where the
   connector uses personal accounts.
3. In the choice picker, move with the arrow keys and press `Enter` to select a
   value, or `Esc` to cancel without changing what you typed. Selecting replaces
   the value draft only; nothing is saved yet.
4. Edit the value further if needed, then press `Ctrl+s` to save it through the
   usual config path, or `Esc` to leave without saving.

Keys without a choice source are typed directly. If the tracker returns no
choices, the editor says so inline; if the lookup fails, the server's diagnostic
appears inline in full. In both cases, and after cancelling the picker, the key
and value you typed are kept, so you can enter the value manually.
