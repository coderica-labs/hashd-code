# Hashd Workflow Contracts

## Scope and related references

This document owns FSM and sub-FSM workflow semantics: states, transitions,
guards, outcomes, ownership, stops, recovery and human decisions. Generated
entity tables and drift-checked merge/deadline/base inventories remain here.

Implementation and storage: [Architecture](docs/ARCHITECTURE.md).
Deployment and authentication: [Remote servers](docs/REMOTE.md).
Agent permissions, invocation and directives: [Agent management](docs/AGENT_MANAGEMENT.md).
Command examples: [Walkthrough](docs/walkthrough.md#command-reference).
TUI controls: [Watch](docs/watch.md#watch-ui-keybindings).
Release operations: [Development](DEVELOPMENT.md#release-cuts).

Workflows execute asynchronously. Dispatch starts owned work; a human gate
waits for a decision. Workflow openness alone does not distinguish those two
positions. See [Workstream State Model](#workstream-state-model).

## State Diagram

Legend: [STATE] = FSM macro stage (the `stage` field per the **Workstream State Model** below). Substages (e.g. preflight, select, implement, test, review, qa_gate, commit inside `implementing`) are tracked separately and rendered alongside the macro stage in operator displays — not shown in this diagram.

```mermaid
stateDiagram-v2
    [*] --> active
    active --> implementing : hashd run

    implementing --> implementing : start_impl (internal)
    implementing --> awaiting_human_review : await_review
    implementing --> merge_conflicts : rebase_conflict

    awaiting_human_review --> active : reject (iterate)
    awaiting_human_review --> implementing : start_impl (approve, more commits)
    awaiting_human_review --> ready_to_merge : all_commits_done

    active --> ready_to_merge : all_commits_done
    active --> merge_conflicts : rebase_conflict

    ready_to_merge --> final_review_with_concerns : final_review_concerns
    ready_to_merge --> merge_conflicts : rebase_conflict
    final_review_with_concerns --> ready_to_merge : approve
    final_review_with_concerns --> active : reject (fix commit)
    final_review_with_concerns --> merge_conflicts : rebase_conflict

    ready_to_merge --> active : add_commit
    ready_to_merge --> merging : hashd merge (local)
    ready_to_merge --> pr_open : hashd pr create (pr mode)
    final_review_with_concerns --> merging : hashd merge
    final_review_with_concerns --> pr_open : PR tracking only (hashd pr create refused, names reject and approve)

    pr_open --> pr_approved : PR approved
    pr_open --> active : hashd reject (FIX commit, PR kept open)
    pr_open --> merge_conflicts : rebase_conflict
    pr_approved --> active : hashd reject (FIX commit, PR kept open)
    pr_approved --> merging : hashd merge
    pr_approved --> merge_conflicts : rebase_conflict

    merging --> merged : merge_success
    merging --> merge_conflicts : merge_conflict
    merging --> merge_test_failed : post_rebase_test_failed
    merging --> ready_to_merge : merge_aborted
    merging --> pr_open : merge_aborted_to_pr_open
    merging --> pr_approved : merge_aborted_to_pr_approved
    merging --> pr_open : push_for_pr

    active --> merge_test_failed : post_rebase_test_failed (gate-time semantic break)
    implementing --> merge_test_failed : post_rebase_test_failed (gate recovery exhausted)
    ready_to_merge --> merge_test_failed : post_rebase_test_failed
    final_review_with_concerns --> merge_test_failed : post_rebase_test_failed
    pr_open --> merge_test_failed : post_rebase_test_failed
    pr_approved --> merge_test_failed : post_rebase_test_failed

    merge_test_failed --> active : add_fix_commit / add_commit
    merge_test_failed --> merging : hashd merge
    merge_test_failed --> resolving : start_resolve (AI semantic-break fix)
    merge_test_failed --> closed : hashd close
    merge_test_failed --> merge_conflicts : rebase_conflict (re-run gate or publish now conflicts)
    merge_test_failed --> ready_to_merge : all_commits_done (hashd run; re-run gate passes)

    merge_conflicts --> active : resolve_conflicts
    merge_conflicts --> merging : start_merge
    merge_conflicts --> resolving : start_resolve (AI)
    merge_conflicts --> ready_to_merge : all_commits_done
    merge_conflicts --> merge_test_failed : post_rebase_test_failed (re-run gate rebases cleanly, tests fail)

    resolving --> implementing : resolve_resume_run (interrupted runner gate resolved, or resolved and push failed; any origin when a verification failure schedules a FIX)
    resolving --> pr_open : resolve_success (resolved, or resolved and push failed)
    resolving --> ready_to_merge : resolve_success_no_pr (resolved, or resolved and push failed)
    resolving --> merge_conflicts : resolve_failed
    resolving --> merge_test_failed : resolve_test_failed (verification failed; no FIX scheduled)

    merged --> [*]

    note right of active : hashd close from most states -> closed
    note right of closed : hashd close --no-changes -> closed_no_changes
```

**Legend:** [STATE] = FSM macro stage. Substages (implement, test, review, etc.) run within `implementing` and are tracked via the substage / sub-FSM model — they're persisted (via `runner_stage`) and surfaced alongside the macro stage in operator displays. See **Workstream State Model** below.

Select fires `start_impl` every time it hands out a micro-commit, after any bound-FIX hand-off. The contract allows it from `active` and `awaiting_human_review` into `implementing` (with its `state_changed`) and from `implementing` as an internal self-row that records nothing; from any other state the table refuses it, and the run fails at select with a `select_outcome` refusal naming the state, recording no `mc_selected` row and starting no implementer.

**Terminal stages:** `merged` (code landed; archive may still be working),
`closed` (hashd close), `closed_no_changes` (hashd close --no-changes, from
any state close leaves; through `hashd close <story>` the story's requirement
is met, so its REQS sections are burned, never returned as open prose; the
legacy workstream close returns the story for re-planning and burns nothing).
`closed` and `closed_no_changes` can be reopened via `hashd open`; `merged`
cannot. Entity terminality is not a substitute for the owning operation's
completion condition.

### ready_to_merge vs final_review_with_concerns

Both states indicate all micro-commits are complete. The difference is the final branch review verdict:

| State | Final Review | Meaning |
|-------|--------------|---------|
| `ready_to_merge` | APPROVE | Green light - no concerns |
| `final_review_with_concerns` | CONCERNS | Human should review concerns before proceeding |

**Approve over open findings needs confirmation:** Both states allow merge and edit; only `ready_to_merge` allows create PR. At `final_review_with_concerns` PR create is withheld and refused with one Diagnostic whose next steps are `hashd reject -f` and `hashd approve`, also when the workstream still holds a PR from a FIX round. At `final_review_with_concerns` approve is offered whenever a final review is recorded and no other work runs on the story. With every finding of the latest final review dismissed (each covered by a ruling `hashd workstream acknowledge <story> <review>#F<n>` records) it needs nothing more. With findings still open, the approve row carries a server-authored confirmation naming their count (`confirm`; the table declares it on the approve edge as `confirm: final_review_findings_open`, decided only on an available row and afresh under the lock at the press, so a withheld row carries none), and an approve request without `confirm_findings` (`hashd approve <story> -y`) is refused with one Diagnostic stating the count, naming every open finding and its text, and leading with `hashd approve <story> -y` before the per-finding `hashd workstream acknowledge` steps and `hashd reject -f`; nothing is recorded or moved. A confirmed approve resolves one ruling with source `approve` per finding still open before anything is written, and its dispatched continuation carries them (resolved, with the approving author and the approve's feedback as each ruling's reason) and records them as its first write, before any of its work -- provisioning, cycles, gates -- can end it: durably, as the continuation's own activity, so neither a handler that exits or fails after the dispatch nor a run that ends before its merge gate loses a ruling. A recording that exhausts its retries ends the run before any work and records a failed final-review outcome whole, whose Diagnostic names the unwritten findings and the recovery that finishes them by hand. Rulings are never recorded when the approve is refused or its dispatch definitely fails. The approve then takes the story through the merge gate as an approving final review does: the gate's full test run, its documentation commit, the same outcomes and ending stage, with no fix commit and no second final-review agent call. After the approve, reads take the approved review as approved, as they take a nit-only dismissal.

**Transitions:**
- `ready_to_merge` -> `final_review_with_concerns`: Via `final_review_concerns` trigger (final review found issues)
- `final_review_with_concerns` -> `ready_to_merge`: Via `approve` trigger (`hashd approve`, confirmed with `-y` while findings are open; the dispatched run continuation runs the merge gate)
- `final_review_with_concerns` -> `active`: Via `reject` trigger (generate fix commit)

---

## Entity State Contracts (generated)

The **State Diagram** above is authored. The block below is generated from the
FSM contract JSONs (`server/internal/fsm/*_fsm.json`) plus a scan of the dispatch
code, and pinned by a drift test: `cd server && task generate:state-docs`
regenerates it, and the plain test run fails the build when it is stale. For each
entity it lists the states, a mermaid diagram, and every transition's trigger
with how that trigger is dispatched. This is the derivable half; where a path
lands on failure is not statically derivable and is described by hand in the
publish and conflict-resolution prose, not generated here.

<!-- BEGIN GENERATED: entity-state-contracts -->

_Generated by `task generate:state-docs` from the FSM contract JSONs and a scan
of the dispatch code (`server/internal/fsm/contract_dispatch_test.go`). Do not
edit by hand. Where each path LANDS ON FAILURE is not statically derivable and
is hand-written prose OUTSIDE this block._

Dispatch column: **operator** = a state-changing REST route fires it (directly, or by resolving source->dest at an internal/api call site); **system** = a flow/runner fires it (or resolves source->dest at a non-API empty-trigger call); **dynamic** = dispatched as a variable, emitter not statically nameable; **orphaned** = in the contract with no dispatcher.

### repo

**States:** `active`, `ignore`, `primary`, `reference`

```mermaid
stateDiagram-v2
    active --> primary : promote_to_primary
    active --> reference : set_reference
    active --> ignore : soft_delete
    ignore --> primary : promote_to_primary
    ignore --> active : set_active
    ignore --> reference : set_reference
    reference --> primary : promote_to_primary
    reference --> active : set_active
    reference --> ignore : soft_delete
```

| trigger | source -> dest | dispatch |
|---|---|---|
| `promote_to_primary` | `active` -> `primary` | operator -- resolved source->dest at internal/api/repos_handlers.go |
| `set_reference` | `active` -> `reference` | operator -- resolved source->dest at internal/api/repos_handlers.go |
| `soft_delete` | `active` -> `ignore` | operator -- resolved source->dest at internal/api/repos_handlers.go |
| `promote_to_primary` | `ignore` -> `primary` | operator -- resolved source->dest at internal/api/repos_handlers.go |
| `set_active` | `ignore` -> `active` | operator -- resolved source->dest at internal/api/repos_handlers.go |
| `set_reference` | `ignore` -> `reference` | operator -- resolved source->dest at internal/api/repos_handlers.go |
| `promote_to_primary` | `reference` -> `primary` | operator -- resolved source->dest at internal/api/repos_handlers.go |
| `set_active` | `reference` -> `active` | operator -- resolved source->dest at internal/api/repos_handlers.go |
| `soft_delete` | `reference` -> `ignore` | operator -- resolved source->dest at internal/api/repos_handlers.go |

### story

**States:** `abandoned`, `abandoning`, `already_done`, `approved`, `arc_proposal`, `closed_by_person`, `draft`, `draft_failed`, `drafting`, `editing`, `implemented`, `implementing`, `pending`, `queued`, `split_proposal`

```mermaid
stateDiagram-v2
    abandoned --> already_done : reopen
    abandoned --> approved : reopen
    abandoned --> draft : reopen
    abandoned --> draft_failed : reopen
    abandoned --> pending : reopen
    abandoned --> queued : reopen
    abandoning --> abandoned : abandon
    already_done --> abandoned : abandon
    already_done --> abandoning : begin_abandon
    already_done --> closed_by_person : close_by_person
    already_done --> editing : start_edit
    approved --> abandoned : abandon
    approved --> abandoning : begin_abandon
    approved --> closed_by_person : close_by_person
    approved --> implemented : complete_arc
    approved --> draft : replan
    approved --> arc_proposal : request_arc_proposal
    approved --> split_proposal : request_split_proposal
    approved --> editing : start_edit
    approved --> implementing : start_impl
    approved --> draft : unapprove
    arc_proposal --> approved : approve_arc_proposal
    arc_proposal --> approved : cancel_arc_proposal
    arc_proposal --> draft : cancel_arc_proposal
    arc_proposal --> arc_proposal : cancel_arc_revision
    arc_proposal --> approved : discard_arc_proposal
    arc_proposal --> draft : discard_arc_proposal
    arc_proposal --> arc_proposal : resume_arc_proposal
    arc_proposal --> arc_proposal : retry_arc_proposal
    arc_proposal --> arc_proposal : revise_arc_proposal
    draft --> abandoned : abandon
    draft --> approved : accept
    draft --> abandoning : begin_abandon
    draft --> closed_by_person : close_by_person
    draft --> pending : park_for_prerequisites
    draft --> queued : repository_answered
    draft --> arc_proposal : request_arc_proposal
    draft --> split_proposal : request_split_proposal
    draft --> editing : start_edit
    draft_failed --> abandoned : abandon
    draft_failed --> abandoning : begin_abandon
    draft_failed --> closed_by_person : close_by_person
    draft_failed --> pending : park_for_prerequisites
    draft_failed --> drafting : retry
    draft_failed --> editing : start_edit
    drafting --> abandoned : abandon
    drafting --> already_done : already_done
    drafting --> abandoning : begin_abandon
    drafting --> draft_failed : cancel
    drafting --> closed_by_person : close_by_person
    drafting --> draft : draft_complete
    drafting --> draft_failed : draft_fail
    drafting --> pending : wait_for_dependencies
    editing --> already_done : already_done
    editing --> already_done : cancel
    editing --> approved : cancel
    editing --> draft : cancel
    editing --> draft_failed : cancel
    editing --> pending : cancel
    editing --> draft_failed : draft_fail
    editing --> pending : draft_fail
    editing --> draft : edit_complete
    editing --> pending : edit_complete
    implementing --> abandoned : abandon
    implementing --> abandoning : begin_abandon
    implementing --> closed_by_person : close_by_person
    implementing --> implemented : impl_complete
    implementing --> draft : replan
    implementing --> approved : unlock
    pending --> abandoned : abandon
    pending --> abandoning : begin_abandon
    pending --> closed_by_person : close_by_person
    pending --> approved : force_accept
    pending --> split_proposal : request_split_proposal
    pending --> editing : start_edit
    pending --> queued : unblock
    queued --> abandoned : abandon
    queued --> abandoning : begin_abandon
    queued --> closed_by_person : close_by_person
    queued --> draft_failed : draft_fail
    queued --> drafting : start_drafting
    split_proposal --> approved : end_split_proposal
    split_proposal --> draft : end_split_proposal
    split_proposal --> pending : end_split_proposal
```

| trigger | source -> dest | dispatch |
|---|---|---|
| `reopen` | `abandoned` -> `already_done` | operator -- internal/api/mutations_open.go |
| `reopen` | `abandoned` -> `approved` | operator -- internal/api/mutations_open.go |
| `reopen` | `abandoned` -> `draft` | operator -- internal/api/mutations_open.go |
| `reopen` | `abandoned` -> `draft_failed` | operator -- internal/api/mutations_open.go |
| `reopen` | `abandoned` -> `pending` | operator -- internal/api/mutations_open.go |
| `reopen` | `abandoned` -> `queued` | operator -- internal/api/mutations_open.go |
| `abandon` | `abandoning` -> `abandoned` | operator -- internal/api/mutations_cancel.go, internal/api/mutations_story.go, internal/reqs/edit_gate.go |
| `abandon` | `already_done` -> `abandoned` | operator -- internal/api/mutations_cancel.go, internal/api/mutations_story.go, internal/reqs/edit_gate.go |
| `begin_abandon` | `already_done` -> `abandoning` | operator -- internal/api/abandon.go |
| `close_by_person` | `already_done` -> `closed_by_person` | system -- internal/mergeflow/archive.go |
| `start_edit` | `already_done` -> `editing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `abandon` | `approved` -> `abandoned` | operator -- internal/api/mutations_cancel.go, internal/api/mutations_story.go, internal/reqs/edit_gate.go |
| `begin_abandon` | `approved` -> `abandoning` | operator -- internal/api/abandon.go |
| `close_by_person` | `approved` -> `closed_by_person` | system -- internal/mergeflow/archive.go |
| `complete_arc` | `approved` -> `implemented` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `replan` | `approved` -> `draft` | operator -- internal/api/mutations_replan.go |
| `request_arc_proposal` | `approved` -> `arc_proposal` | system -- internal/reqs/arc_proposal.go |
| `request_split_proposal` | `approved` -> `split_proposal` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_edit` | `approved` -> `editing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_impl` | `approved` -> `implementing` | operator -- internal/api/lane_planning_hold.go, internal/api/mutations_story_run.go, internal/mergeflow/archive.go |
| `unapprove` | `approved` -> `draft` | operator -- internal/api/mutations_unapprove.go |
| `approve_arc_proposal` | `arc_proposal` -> `approved` | system -- internal/reqs/arc_proposal.go |
| `cancel_arc_proposal` | `arc_proposal` -> `approved` | system -- internal/reqs/arc_proposal.go |
| `cancel_arc_proposal` | `arc_proposal` -> `draft` | system -- internal/reqs/arc_proposal.go |
| `cancel_arc_revision` | `arc_proposal` -> `arc_proposal` | system -- internal/reqs/arc_proposal.go |
| `discard_arc_proposal` | `arc_proposal` -> `approved` | system -- internal/reqs/arc_proposal.go |
| `discard_arc_proposal` | `arc_proposal` -> `draft` | system -- internal/reqs/arc_proposal.go |
| `resume_arc_proposal` | `arc_proposal` -> `arc_proposal` | system -- internal/reqs/arc_proposal.go |
| `retry_arc_proposal` | `arc_proposal` -> `arc_proposal` | system -- internal/reqs/arc_proposal.go |
| `revise_arc_proposal` | `arc_proposal` -> `arc_proposal` | system -- internal/reqs/arc_proposal.go |
| `abandon` | `draft` -> `abandoned` | operator -- internal/api/mutations_cancel.go, internal/api/mutations_story.go, internal/reqs/edit_gate.go |
| `accept` | `draft` -> `approved` | operator -- internal/api/mutations_ownership.go, internal/api/story_approve.go |
| `begin_abandon` | `draft` -> `abandoning` | operator -- internal/api/abandon.go |
| `close_by_person` | `draft` -> `closed_by_person` | system -- internal/mergeflow/archive.go |
| `park_for_prerequisites` | `draft` -> `pending` | operator -- internal/api/story_approve.go, internal/api/story_dependencies.go |
| `repository_answered` | `draft` -> `queued` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `request_arc_proposal` | `draft` -> `arc_proposal` | system -- internal/reqs/arc_proposal.go |
| `request_split_proposal` | `draft` -> `split_proposal` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_edit` | `draft` -> `editing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `abandon` | `draft_failed` -> `abandoned` | operator -- internal/api/mutations_cancel.go, internal/api/mutations_story.go, internal/reqs/edit_gate.go |
| `begin_abandon` | `draft_failed` -> `abandoning` | operator -- internal/api/abandon.go |
| `close_by_person` | `draft_failed` -> `closed_by_person` | system -- internal/mergeflow/archive.go |
| `park_for_prerequisites` | `draft_failed` -> `pending` | operator -- internal/api/story_approve.go, internal/api/story_dependencies.go |
| `retry` | `draft_failed` -> `drafting` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_edit` | `draft_failed` -> `editing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `abandon` | `drafting` -> `abandoned` | operator -- internal/api/mutations_cancel.go, internal/api/mutations_story.go, internal/reqs/edit_gate.go |
| `already_done` | `drafting` -> `already_done` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `begin_abandon` | `drafting` -> `abandoning` | operator -- internal/api/abandon.go |
| `cancel` | `drafting` -> `draft_failed` | system -- internal/reqs/edit_gate.go |
| `close_by_person` | `drafting` -> `closed_by_person` | system -- internal/mergeflow/archive.go |
| `draft_complete` | `drafting` -> `draft` | system -- internal/pm/repository_proposal.go |
| `draft_fail` | `drafting` -> `draft_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `wait_for_dependencies` | `drafting` -> `pending` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `already_done` | `editing` -> `already_done` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `cancel` | `editing` -> `already_done` | system -- internal/reqs/edit_gate.go |
| `cancel` | `editing` -> `approved` | system -- internal/reqs/edit_gate.go |
| `cancel` | `editing` -> `draft` | system -- internal/reqs/edit_gate.go |
| `cancel` | `editing` -> `draft_failed` | system -- internal/reqs/edit_gate.go |
| `cancel` | `editing` -> `pending` | system -- internal/reqs/edit_gate.go |
| `draft_fail` | `editing` -> `draft_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `draft_fail` | `editing` -> `pending` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `edit_complete` | `editing` -> `draft` | operator -- internal/api/housekeeping.go |
| `edit_complete` | `editing` -> `pending` | operator -- internal/api/housekeeping.go |
| `abandon` | `implementing` -> `abandoned` | operator -- internal/api/mutations_cancel.go, internal/api/mutations_story.go, internal/reqs/edit_gate.go |
| `begin_abandon` | `implementing` -> `abandoning` | operator -- internal/api/abandon.go |
| `close_by_person` | `implementing` -> `closed_by_person` | system -- internal/mergeflow/archive.go |
| `impl_complete` | `implementing` -> `implemented` | system -- internal/mergeflow/archive.go |
| `replan` | `implementing` -> `draft` | operator -- internal/api/mutations_replan.go |
| `unlock` | `implementing` -> `approved` | operator -- internal/api/mutations_state.go |
| `abandon` | `pending` -> `abandoned` | operator -- internal/api/mutations_cancel.go, internal/api/mutations_story.go, internal/reqs/edit_gate.go |
| `begin_abandon` | `pending` -> `abandoning` | operator -- internal/api/abandon.go |
| `close_by_person` | `pending` -> `closed_by_person` | system -- internal/mergeflow/archive.go |
| `force_accept` | `pending` -> `approved` | operator -- internal/api/mutations_ownership.go |
| `request_split_proposal` | `pending` -> `split_proposal` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_edit` | `pending` -> `editing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `unblock` | `pending` -> `queued` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `abandon` | `queued` -> `abandoned` | operator -- internal/api/mutations_cancel.go, internal/api/mutations_story.go, internal/reqs/edit_gate.go |
| `begin_abandon` | `queued` -> `abandoning` | operator -- internal/api/abandon.go |
| `close_by_person` | `queued` -> `closed_by_person` | system -- internal/mergeflow/archive.go |
| `draft_fail` | `queued` -> `draft_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_drafting` | `queued` -> `drafting` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `end_split_proposal` | `split_proposal` -> `approved` | operator -- internal/api/plan_split_apply.go, internal/reqs/split_proposal_hold.go |
| `end_split_proposal` | `split_proposal` -> `draft` | operator -- internal/api/plan_split_apply.go, internal/reqs/split_proposal_hold.go |
| `end_split_proposal` | `split_proposal` -> `pending` | operator -- internal/api/plan_split_apply.go, internal/reqs/split_proposal_hold.go |

### suggestion

**States:** `available`, `claimed`, `dismissed`, `done`

```mermaid
stateDiagram-v2
    available --> claimed : claim
    available --> dismissed : dismiss
    claimed --> done : complete
    claimed --> available : revert
    dismissed --> available : restore
```

| trigger | source -> dest | dispatch |
|---|---|---|
| `claim` | `available` -> `claimed` | operator -- internal/api/mutations_open.go, internal/api/mutations_plan.go |
| `dismiss` | `available` -> `dismissed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `complete` | `claimed` -> `done` | operator -- internal/api/mutations_story.go, internal/pm/story_result.go |
| `revert` | `claimed` -> `available` | operator -- internal/api/mutations_plan.go, internal/api/mutations_plan_reconcile.go |
| `restore` | `dismissed` -> `available` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |

### workstream

**States:** `active`, `awaiting_human_review`, `closed`, `closed_no_changes`, `final_review_with_concerns`, `implementing`, `merge_conflicts`, `merge_test_failed`, `merged`, `merging`, `pr_approved`, `pr_open`, `provisioning`, `ready_to_merge`, `rebasing`, `resolving`

```mermaid
stateDiagram-v2
    active --> active : add_commit
    active --> ready_to_merge : all_commits_done
    active --> awaiting_human_review : await_review
    active --> closed : close
    active --> closed_no_changes : close_no_changes
    active --> active : edit_commit
    active --> active : feedback
    active --> active : human_edit_commit
    active --> active : human_edit_discard
    active --> active : human_edit_save
    active --> merge_test_failed : post_rebase_test_failed
    active --> merge_conflicts : rebase_conflict
    active --> active : reject
    active --> active : replan
    active --> active : reset
    active --> active : run
    active --> active : runner_move
    active --> active : skip
    active --> implementing : start_impl
    active --> implementing : start_merge_gate_fix
    awaiting_human_review --> awaiting_human_review : add_commit
    awaiting_human_review --> ready_to_merge : all_commits_done
    awaiting_human_review --> active : approve
    awaiting_human_review --> closed : close
    awaiting_human_review --> closed_no_changes : close_no_changes
    awaiting_human_review --> awaiting_human_review : edit_commit
    awaiting_human_review --> awaiting_human_review : feedback
    awaiting_human_review --> awaiting_human_review : human_edit_commit
    awaiting_human_review --> awaiting_human_review : human_edit_discard
    awaiting_human_review --> awaiting_human_review : human_edit_save
    awaiting_human_review --> active : reject
    awaiting_human_review --> active : replan
    awaiting_human_review --> active : reset
    awaiting_human_review --> awaiting_human_review : run
    awaiting_human_review --> active : runner_move
    awaiting_human_review --> awaiting_human_review : skip
    awaiting_human_review --> implementing : start_impl
    closed --> active : reopen
    closed --> active : reset
    closed_no_changes --> active : reopen
    closed_no_changes --> active : reset
    final_review_with_concerns --> ready_to_merge : approve
    final_review_with_concerns --> closed : close
    final_review_with_concerns --> closed_no_changes : close_no_changes
    final_review_with_concerns --> pr_open : create_pr
    final_review_with_concerns --> final_review_with_concerns : edit_commit
    final_review_with_concerns --> final_review_with_concerns : feedback
    final_review_with_concerns --> final_review_with_concerns : human_edit_commit
    final_review_with_concerns --> final_review_with_concerns : human_edit_discard
    final_review_with_concerns --> final_review_with_concerns : human_edit_save
    final_review_with_concerns --> merge_test_failed : post_rebase_test_failed
    final_review_with_concerns --> merge_conflicts : rebase_conflict
    final_review_with_concerns --> active : reject
    final_review_with_concerns --> active : replan
    final_review_with_concerns --> active : reset
    final_review_with_concerns --> final_review_with_concerns : runner_move
    final_review_with_concerns --> final_review_with_concerns : skip
    final_review_with_concerns --> merging : start_merge
    final_review_with_concerns --> implementing : start_merge_gate_fix
    final_review_with_concerns --> rebasing : start_rebase
    implementing --> implementing : add_commit
    implementing --> active : add_fix_commit
    implementing --> ready_to_merge : all_commits_done
    implementing --> awaiting_human_review : await_review
    implementing --> closed : close
    implementing --> closed_no_changes : close_no_changes
    implementing --> implementing : edit_commit
    implementing --> implementing : feedback
    implementing --> final_review_with_concerns : final_review_concerns
    implementing --> merged : github_merged
    implementing --> implementing : human_edit_commit
    implementing --> implementing : human_edit_discard
    implementing --> implementing : human_edit_save
    implementing --> pr_open : merge_gate_fix_verified
    implementing --> ready_to_merge : merge_gate_fix_verified
    implementing --> merge_test_failed : post_rebase_test_failed
    implementing --> merge_conflicts : rebase_conflict
    implementing --> active : replan
    implementing --> active : reset
    implementing --> implementing : run
    implementing --> implementing : runner_move
    implementing --> implementing : skip
    implementing --> implementing : start_impl
    implementing --> rebasing : start_rebase
    merge_conflicts --> active : add_commit
    merge_conflicts --> ready_to_merge : all_commits_done
    merge_conflicts --> closed : close
    merge_conflicts --> closed_no_changes : close_no_changes
    merge_conflicts --> merge_conflicts : edit_commit
    merge_conflicts --> merge_conflicts : feedback
    merge_conflicts --> merge_conflicts : human_edit_commit
    merge_conflicts --> merge_conflicts : human_edit_discard
    merge_conflicts --> merge_conflicts : human_edit_save
    merge_conflicts --> merge_test_failed : post_rebase_test_failed
    merge_conflicts --> pr_open : push_for_pr
    merge_conflicts --> active : reset
    merge_conflicts --> active : resolve_conflicts
    merge_conflicts --> merge_conflicts : run
    merge_conflicts --> merge_conflicts : runner_move
    merge_conflicts --> merge_conflicts : skip
    merge_conflicts --> merging : start_merge
    merge_conflicts --> resolving : start_resolve
    merge_test_failed --> active : add_commit
    merge_test_failed --> active : add_fix_commit
    merge_test_failed --> ready_to_merge : all_commits_done
    merge_test_failed --> closed : close
    merge_test_failed --> closed_no_changes : close_no_changes
    merge_test_failed --> merge_test_failed : edit_commit
    merge_test_failed --> merge_test_failed : feedback
    merge_test_failed --> merge_test_failed : human_edit_commit
    merge_test_failed --> merge_test_failed : human_edit_discard
    merge_test_failed --> merge_test_failed : human_edit_save
    merge_test_failed --> merge_conflicts : rebase_conflict
    merge_test_failed --> active : reset
    merge_test_failed --> merge_test_failed : run
    merge_test_failed --> merge_test_failed : runner_move
    merge_test_failed --> merge_test_failed : skip
    merge_test_failed --> merging : start_merge
    merge_test_failed --> implementing : start_merge_gate_fix
    merge_test_failed --> rebasing : start_rebase
    merge_test_failed --> resolving : start_resolve
    merged --> merged : start_merge
    merging --> merging : feedback
    merging --> ready_to_merge : merge_aborted
    merging --> final_review_with_concerns : merge_aborted_to_concerns
    merging --> pr_approved : merge_aborted_to_pr_approved
    merging --> pr_open : merge_aborted_to_pr_open
    merging --> merge_conflicts : merge_conflict
    merging --> merged : merge_success
    merging --> merge_test_failed : post_rebase_test_failed
    merging --> pr_open : push_for_pr
    pr_approved --> active : add_fix_commit
    pr_approved --> awaiting_human_review : await_review
    pr_approved --> closed : close
    pr_approved --> closed_no_changes : close_no_changes
    pr_approved --> pr_approved : edit_commit
    pr_approved --> pr_approved : feedback
    pr_approved --> merged : github_merged
    pr_approved --> pr_approved : human_edit_commit
    pr_approved --> pr_approved : human_edit_discard
    pr_approved --> pr_approved : human_edit_save
    pr_approved --> active : merge_gate_blocked
    pr_approved --> merge_test_failed : post_rebase_test_failed
    pr_approved --> pr_open : pr_approval_withdrawn
    pr_approved --> awaiting_human_review : pr_closed
    pr_approved --> merge_conflicts : rebase_conflict
    pr_approved --> active : reject
    pr_approved --> active : replan
    pr_approved --> active : reset
    pr_approved --> pr_approved : run
    pr_approved --> pr_approved : runner_move
    pr_approved --> pr_approved : skip
    pr_approved --> merging : start_merge
    pr_approved --> implementing : start_merge_gate_fix
    pr_approved --> rebasing : start_rebase
    pr_open --> active : add_fix_commit
    pr_open --> awaiting_human_review : await_review
    pr_open --> closed : close
    pr_open --> closed_no_changes : close_no_changes
    pr_open --> pr_open : edit_commit
    pr_open --> pr_open : feedback
    pr_open --> merged : github_merged
    pr_open --> pr_open : human_edit_commit
    pr_open --> pr_open : human_edit_discard
    pr_open --> pr_open : human_edit_save
    pr_open --> active : merge_gate_blocked
    pr_open --> merge_test_failed : post_rebase_test_failed
    pr_open --> pr_approved : pr_approved
    pr_open --> awaiting_human_review : pr_closed
    pr_open --> merge_conflicts : rebase_conflict
    pr_open --> active : reject
    pr_open --> active : replan
    pr_open --> active : reset
    pr_open --> pr_open : run
    pr_open --> pr_open : runner_move
    pr_open --> pr_open : skip
    pr_open --> merging : start_merge
    pr_open --> implementing : start_merge_gate_fix
    pr_open --> rebasing : start_rebase
    provisioning --> closed : close
    provisioning --> closed_no_changes : close_no_changes
    provisioning --> provisioning : feedback
    provisioning --> active : override_baseline
    provisioning --> active : provision_complete
    provisioning --> active : reset
    provisioning --> provisioning : run
    provisioning --> provisioning : runner_move
    ready_to_merge --> active : add_commit
    ready_to_merge --> active : add_fix_commit
    ready_to_merge --> awaiting_human_review : await_review
    ready_to_merge --> closed : close
    ready_to_merge --> closed_no_changes : close_no_changes
    ready_to_merge --> pr_open : create_pr
    ready_to_merge --> ready_to_merge : edit_commit
    ready_to_merge --> ready_to_merge : feedback
    ready_to_merge --> final_review_with_concerns : final_review_concerns
    ready_to_merge --> ready_to_merge : human_edit_commit
    ready_to_merge --> ready_to_merge : human_edit_discard
    ready_to_merge --> ready_to_merge : human_edit_save
    ready_to_merge --> active : merge_gate_blocked
    ready_to_merge --> merge_test_failed : post_rebase_test_failed
    ready_to_merge --> merge_conflicts : rebase_conflict
    ready_to_merge --> active : reject
    ready_to_merge --> active : replan
    ready_to_merge --> active : reset
    ready_to_merge --> ready_to_merge : run
    ready_to_merge --> ready_to_merge : runner_move
    ready_to_merge --> ready_to_merge : skip
    ready_to_merge --> merging : start_merge
    ready_to_merge --> implementing : start_merge_gate_fix
    ready_to_merge --> rebasing : start_rebase
    rebasing --> closed : close
    rebasing --> closed_no_changes : close_no_changes
    rebasing --> rebasing : feedback
    rebasing --> rebasing : rebase_cancel
    rebasing --> rebasing : rebase_continue
    rebasing --> rebasing : rebase_resolve
    rebasing --> active : rebase_return_active
    rebasing --> final_review_with_concerns : rebase_return_concerns
    rebasing --> implementing : rebase_return_implementing
    rebasing --> merge_test_failed : rebase_return_merge_test_failed
    rebasing --> pr_approved : rebase_return_pr_approved
    rebasing --> pr_open : rebase_return_pr_open
    rebasing --> ready_to_merge : rebase_return_ready_to_merge
    resolving --> closed : close
    resolving --> closed_no_changes : close_no_changes
    resolving --> resolving : feedback
    resolving --> merge_conflicts : resolve_failed
    resolving --> implementing : resolve_resume_run
    resolving --> pr_open : resolve_success
    resolving --> ready_to_merge : resolve_success_no_pr
    resolving --> merge_test_failed : resolve_test_failed
```

| trigger | source -> dest | dispatch |
|---|---|---|
| `add_commit` | `active` -> `active` | system -- internal/reqs/add_commit.go |
| `all_commits_done` | `active` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `await_review` | `active` -> `awaiting_human_review` | operator -- internal/api/mutations.go, internal/runflow/breakdown_records.go |
| `close` | `active` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `active` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `edit_commit` | `active` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `feedback` | `active` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_commit` | `active` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_discard` | `active` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_save` | `active` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `post_rebase_test_failed` | `active` -> `merge_test_failed` | system -- internal/mergeflow/admission.go |
| `rebase_conflict` | `active` -> `merge_conflicts` | operator -- internal/api/runners/runner_stage_pr_conflict.go |
| `reject` | `active` -> `active` | operator -- internal/api/mutations.go |
| `replan` | `active` -> `active` | operator -- internal/api/mutations_replan.go |
| `reset` | `active` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `run` | `active` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `runner_move` | `active` -> `active` | operator -- internal/api/workstream_placement_move.go |
| `skip` | `active` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_impl` | `active` -> `implementing` | system -- internal/runflow/selectstage.go |
| `start_merge_gate_fix` | `active` -> `implementing` | system -- internal/runflow/mergegate_plan_records.go |
| `add_commit` | `awaiting_human_review` -> `awaiting_human_review` | system -- internal/reqs/add_commit.go |
| `all_commits_done` | `awaiting_human_review` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `approve` | `awaiting_human_review` -> `active` | operator -- internal/api/mutations.go |
| `close` | `awaiting_human_review` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `awaiting_human_review` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `edit_commit` | `awaiting_human_review` -> `awaiting_human_review` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `feedback` | `awaiting_human_review` -> `awaiting_human_review` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_commit` | `awaiting_human_review` -> `awaiting_human_review` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_discard` | `awaiting_human_review` -> `awaiting_human_review` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_save` | `awaiting_human_review` -> `awaiting_human_review` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `reject` | `awaiting_human_review` -> `active` | operator -- internal/api/mutations.go |
| `replan` | `awaiting_human_review` -> `active` | operator -- internal/api/mutations_replan.go |
| `reset` | `awaiting_human_review` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `run` | `awaiting_human_review` -> `awaiting_human_review` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `runner_move` | `awaiting_human_review` -> `active` | operator -- internal/api/workstream_placement_move.go |
| `skip` | `awaiting_human_review` -> `awaiting_human_review` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_impl` | `awaiting_human_review` -> `implementing` | system -- internal/runflow/selectstage.go |
| `reopen` | `closed` -> `active` | operator -- internal/api/mutations_open.go |
| `reset` | `closed` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `reopen` | `closed_no_changes` -> `active` | operator -- internal/api/mutations_open.go |
| `reset` | `closed_no_changes` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `approve` | `final_review_with_concerns` -> `ready_to_merge` | operator -- internal/api/mutations.go |
| `close` | `final_review_with_concerns` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `final_review_with_concerns` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `create_pr` | `final_review_with_concerns` -> `pr_open` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `edit_commit` | `final_review_with_concerns` -> `final_review_with_concerns` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `feedback` | `final_review_with_concerns` -> `final_review_with_concerns` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_commit` | `final_review_with_concerns` -> `final_review_with_concerns` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_discard` | `final_review_with_concerns` -> `final_review_with_concerns` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_save` | `final_review_with_concerns` -> `final_review_with_concerns` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `post_rebase_test_failed` | `final_review_with_concerns` -> `merge_test_failed` | system -- internal/mergeflow/admission.go |
| `rebase_conflict` | `final_review_with_concerns` -> `merge_conflicts` | operator -- internal/api/runners/runner_stage_pr_conflict.go |
| `reject` | `final_review_with_concerns` -> `active` | operator -- internal/api/mutations.go |
| `replan` | `final_review_with_concerns` -> `active` | operator -- internal/api/mutations_replan.go |
| `reset` | `final_review_with_concerns` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `runner_move` | `final_review_with_concerns` -> `final_review_with_concerns` | operator -- internal/api/workstream_placement_move.go |
| `skip` | `final_review_with_concerns` -> `final_review_with_concerns` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_merge` | `final_review_with_concerns` -> `merging` | system -- internal/mergeflow/approved_stage.go |
| `start_merge_gate_fix` | `final_review_with_concerns` -> `implementing` | system -- internal/runflow/mergegate_plan_records.go |
| `start_rebase` | `final_review_with_concerns` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `add_commit` | `implementing` -> `implementing` | system -- internal/reqs/add_commit.go |
| `add_fix_commit` | `implementing` -> `active` | system -- internal/runflow/finalreviewconcerns.go, internal/runflow/recovery_answer.go |
| `all_commits_done` | `implementing` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `await_review` | `implementing` -> `awaiting_human_review` | operator -- internal/api/mutations.go, internal/runflow/breakdown_records.go |
| `close` | `implementing` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `implementing` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `edit_commit` | `implementing` -> `implementing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `feedback` | `implementing` -> `implementing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `final_review_concerns` | `implementing` -> `final_review_with_concerns` | system -- internal/runflow/finalreviewconcerns.go |
| `github_merged` | `implementing` -> `merged` | operator -- internal/api/runners/runner_stage_merge_landing.go |
| `human_edit_commit` | `implementing` -> `implementing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_discard` | `implementing` -> `implementing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_save` | `implementing` -> `implementing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `merge_gate_fix_verified` | `implementing` -> `pr_open` | system -- internal/runflow/mergereadyreconcile.go |
| `merge_gate_fix_verified` | `implementing` -> `ready_to_merge` | system -- internal/runflow/mergereadyreconcile.go |
| `post_rebase_test_failed` | `implementing` -> `merge_test_failed` | system -- internal/mergeflow/admission.go |
| `rebase_conflict` | `implementing` -> `merge_conflicts` | operator -- internal/api/runners/runner_stage_pr_conflict.go |
| `replan` | `implementing` -> `active` | operator -- internal/api/mutations_replan.go |
| `reset` | `implementing` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `run` | `implementing` -> `implementing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `runner_move` | `implementing` -> `implementing` | operator -- internal/api/workstream_placement_move.go |
| `skip` | `implementing` -> `implementing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_impl` | `implementing` -> `implementing` | system -- internal/runflow/selectstage.go |
| `start_rebase` | `implementing` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `add_commit` | `merge_conflicts` -> `active` | system -- internal/reqs/add_commit.go |
| `all_commits_done` | `merge_conflicts` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `close` | `merge_conflicts` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `merge_conflicts` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `edit_commit` | `merge_conflicts` -> `merge_conflicts` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `feedback` | `merge_conflicts` -> `merge_conflicts` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_commit` | `merge_conflicts` -> `merge_conflicts` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_discard` | `merge_conflicts` -> `merge_conflicts` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_save` | `merge_conflicts` -> `merge_conflicts` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `post_rebase_test_failed` | `merge_conflicts` -> `merge_test_failed` | system -- internal/mergeflow/admission.go |
| `push_for_pr` | `merge_conflicts` -> `pr_open` | operator -- internal/api/runners/runner_stage_pr_landing.go, internal/mergeflow/push_for_pr_stage.go |
| `reset` | `merge_conflicts` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `resolve_conflicts` | `merge_conflicts` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `run` | `merge_conflicts` -> `merge_conflicts` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `runner_move` | `merge_conflicts` -> `merge_conflicts` | operator -- internal/api/workstream_placement_move.go |
| `skip` | `merge_conflicts` -> `merge_conflicts` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_merge` | `merge_conflicts` -> `merging` | system -- internal/mergeflow/approved_stage.go |
| `start_resolve` | `merge_conflicts` -> `resolving` | operator -- internal/api/mutations_dispatch.go, internal/api/resolve_undo_authority.go |
| `add_commit` | `merge_test_failed` -> `active` | system -- internal/reqs/add_commit.go |
| `add_fix_commit` | `merge_test_failed` -> `active` | system -- internal/runflow/finalreviewconcerns.go, internal/runflow/recovery_answer.go |
| `all_commits_done` | `merge_test_failed` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `close` | `merge_test_failed` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `merge_test_failed` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `edit_commit` | `merge_test_failed` -> `merge_test_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `feedback` | `merge_test_failed` -> `merge_test_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_commit` | `merge_test_failed` -> `merge_test_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_discard` | `merge_test_failed` -> `merge_test_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_save` | `merge_test_failed` -> `merge_test_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `rebase_conflict` | `merge_test_failed` -> `merge_conflicts` | operator -- internal/api/runners/runner_stage_pr_conflict.go |
| `reset` | `merge_test_failed` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `run` | `merge_test_failed` -> `merge_test_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `runner_move` | `merge_test_failed` -> `merge_test_failed` | operator -- internal/api/workstream_placement_move.go |
| `skip` | `merge_test_failed` -> `merge_test_failed` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_merge` | `merge_test_failed` -> `merging` | system -- internal/mergeflow/approved_stage.go |
| `start_merge_gate_fix` | `merge_test_failed` -> `implementing` | system -- internal/runflow/mergegate_plan_records.go |
| `start_rebase` | `merge_test_failed` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_resolve` | `merge_test_failed` -> `resolving` | operator -- internal/api/mutations_dispatch.go, internal/api/resolve_undo_authority.go |
| `start_merge` | `merged` -> `merged` | system -- internal/mergeflow/approved_stage.go |
| `feedback` | `merging` -> `merging` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `merge_aborted` | `merging` -> `ready_to_merge` | system -- internal/mergeflow/admission.go |
| `merge_aborted_to_concerns` | `merging` -> `final_review_with_concerns` | system -- internal/mergeflow/admission.go |
| `merge_aborted_to_pr_approved` | `merging` -> `pr_approved` | system -- internal/mergeflow/admission.go |
| `merge_aborted_to_pr_open` | `merging` -> `pr_open` | system -- internal/mergeflow/admission.go |
| `merge_conflict` | `merging` -> `merge_conflicts` | system -- internal/mergeflow/admission.go, internal/mergeflow/completion_merge.go |
| `merge_success` | `merging` -> `merged` | operator -- internal/api/runners/runner_stage_merge_landing.go |
| `post_rebase_test_failed` | `merging` -> `merge_test_failed` | system -- internal/mergeflow/admission.go |
| `push_for_pr` | `merging` -> `pr_open` | operator -- internal/api/runners/runner_stage_pr_landing.go, internal/mergeflow/push_for_pr_stage.go |
| `add_fix_commit` | `pr_approved` -> `active` | system -- internal/runflow/finalreviewconcerns.go, internal/runflow/recovery_answer.go |
| `await_review` | `pr_approved` -> `awaiting_human_review` | operator -- internal/api/mutations.go, internal/runflow/breakdown_records.go |
| `close` | `pr_approved` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `pr_approved` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `edit_commit` | `pr_approved` -> `pr_approved` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `feedback` | `pr_approved` -> `pr_approved` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `github_merged` | `pr_approved` -> `merged` | operator -- internal/api/runners/runner_stage_merge_landing.go |
| `human_edit_commit` | `pr_approved` -> `pr_approved` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_discard` | `pr_approved` -> `pr_approved` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_save` | `pr_approved` -> `pr_approved` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `merge_gate_blocked` | `pr_approved` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `post_rebase_test_failed` | `pr_approved` -> `merge_test_failed` | system -- internal/mergeflow/admission.go |
| `pr_approval_withdrawn` | `pr_approved` -> `pr_open` | system -- internal/mergeflow/approval_records.go |
| `pr_closed` | `pr_approved` -> `awaiting_human_review` | operator -- internal/api/prwatch.go |
| `rebase_conflict` | `pr_approved` -> `merge_conflicts` | operator -- internal/api/runners/runner_stage_pr_conflict.go |
| `reject` | `pr_approved` -> `active` | operator -- internal/api/mutations.go |
| `replan` | `pr_approved` -> `active` | operator -- internal/api/mutations_replan.go |
| `reset` | `pr_approved` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `run` | `pr_approved` -> `pr_approved` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `runner_move` | `pr_approved` -> `pr_approved` | operator -- internal/api/workstream_placement_move.go |
| `skip` | `pr_approved` -> `pr_approved` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_merge` | `pr_approved` -> `merging` | system -- internal/mergeflow/approved_stage.go |
| `start_merge_gate_fix` | `pr_approved` -> `implementing` | system -- internal/runflow/mergegate_plan_records.go |
| `start_rebase` | `pr_approved` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `add_fix_commit` | `pr_open` -> `active` | system -- internal/runflow/finalreviewconcerns.go, internal/runflow/recovery_answer.go |
| `await_review` | `pr_open` -> `awaiting_human_review` | operator -- internal/api/mutations.go, internal/runflow/breakdown_records.go |
| `close` | `pr_open` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `pr_open` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `edit_commit` | `pr_open` -> `pr_open` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `feedback` | `pr_open` -> `pr_open` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `github_merged` | `pr_open` -> `merged` | operator -- internal/api/runners/runner_stage_merge_landing.go |
| `human_edit_commit` | `pr_open` -> `pr_open` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_discard` | `pr_open` -> `pr_open` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_save` | `pr_open` -> `pr_open` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `merge_gate_blocked` | `pr_open` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `post_rebase_test_failed` | `pr_open` -> `merge_test_failed` | system -- internal/mergeflow/admission.go |
| `pr_approved` | `pr_open` -> `pr_approved` | system -- internal/mergeflow/approval_records.go |
| `pr_closed` | `pr_open` -> `awaiting_human_review` | operator -- internal/api/prwatch.go |
| `rebase_conflict` | `pr_open` -> `merge_conflicts` | operator -- internal/api/runners/runner_stage_pr_conflict.go |
| `reject` | `pr_open` -> `active` | operator -- internal/api/mutations.go |
| `replan` | `pr_open` -> `active` | operator -- internal/api/mutations_replan.go |
| `reset` | `pr_open` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `run` | `pr_open` -> `pr_open` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `runner_move` | `pr_open` -> `pr_open` | operator -- internal/api/workstream_placement_move.go |
| `skip` | `pr_open` -> `pr_open` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_merge` | `pr_open` -> `merging` | system -- internal/mergeflow/approved_stage.go |
| `start_merge_gate_fix` | `pr_open` -> `implementing` | system -- internal/runflow/mergegate_plan_records.go |
| `start_rebase` | `pr_open` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `close` | `provisioning` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `provisioning` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `feedback` | `provisioning` -> `provisioning` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `override_baseline` | `provisioning` -> `active` | operator -- internal/api/mutations_dispatch.go |
| `provision_complete` | `provisioning` -> `active` | system -- internal/runflow/provision_records.go |
| `reset` | `provisioning` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `run` | `provisioning` -> `provisioning` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `runner_move` | `provisioning` -> `provisioning` | operator -- internal/api/workstream_placement_move.go |
| `add_commit` | `ready_to_merge` -> `active` | system -- internal/reqs/add_commit.go |
| `add_fix_commit` | `ready_to_merge` -> `active` | system -- internal/runflow/finalreviewconcerns.go, internal/runflow/recovery_answer.go |
| `await_review` | `ready_to_merge` -> `awaiting_human_review` | operator -- internal/api/mutations.go, internal/runflow/breakdown_records.go |
| `close` | `ready_to_merge` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `ready_to_merge` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `create_pr` | `ready_to_merge` -> `pr_open` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `edit_commit` | `ready_to_merge` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `feedback` | `ready_to_merge` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `final_review_concerns` | `ready_to_merge` -> `final_review_with_concerns` | system -- internal/runflow/finalreviewconcerns.go |
| `human_edit_commit` | `ready_to_merge` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_discard` | `ready_to_merge` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `human_edit_save` | `ready_to_merge` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `merge_gate_blocked` | `ready_to_merge` -> `active` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `post_rebase_test_failed` | `ready_to_merge` -> `merge_test_failed` | system -- internal/mergeflow/admission.go |
| `rebase_conflict` | `ready_to_merge` -> `merge_conflicts` | operator -- internal/api/runners/runner_stage_pr_conflict.go |
| `reject` | `ready_to_merge` -> `active` | operator -- internal/api/mutations.go |
| `replan` | `ready_to_merge` -> `active` | operator -- internal/api/mutations_replan.go |
| `reset` | `ready_to_merge` -> `active` | operator -- internal/api/mutations_reset.go, internal/api/runners/runner_stage_checkpoint_reset.go |
| `run` | `ready_to_merge` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `runner_move` | `ready_to_merge` -> `ready_to_merge` | operator -- internal/api/workstream_placement_move.go |
| `skip` | `ready_to_merge` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `start_merge` | `ready_to_merge` -> `merging` | system -- internal/mergeflow/approved_stage.go |
| `start_merge_gate_fix` | `ready_to_merge` -> `implementing` | system -- internal/runflow/mergegate_plan_records.go |
| `start_rebase` | `ready_to_merge` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `close` | `rebasing` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `rebasing` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `feedback` | `rebasing` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `rebase_cancel` | `rebasing` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `rebase_continue` | `rebasing` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `rebase_resolve` | `rebasing` -> `rebasing` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `rebase_return_active` | `rebasing` -> `active` | system -- internal/mergeflow/story_rebase_admission.go |
| `rebase_return_concerns` | `rebasing` -> `final_review_with_concerns` | system -- internal/mergeflow/story_rebase_admission.go |
| `rebase_return_implementing` | `rebasing` -> `implementing` | system -- internal/mergeflow/story_rebase_admission.go |
| `rebase_return_merge_test_failed` | `rebasing` -> `merge_test_failed` | system -- internal/mergeflow/story_rebase_admission.go |
| `rebase_return_pr_approved` | `rebasing` -> `pr_approved` | system -- internal/mergeflow/story_rebase_admission.go |
| `rebase_return_pr_open` | `rebasing` -> `pr_open` | system -- internal/mergeflow/story_rebase_admission.go |
| `rebase_return_ready_to_merge` | `rebasing` -> `ready_to_merge` | system -- internal/mergeflow/story_rebase_admission.go |
| `close` | `resolving` -> `closed` | system -- resolved from source->dest by an empty-trigger call |
| `close_no_changes` | `resolving` -> `closed_no_changes` | system -- resolved from source->dest by an empty-trigger call |
| `feedback` | `resolving` -> `resolving` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `resolve_failed` | `resolving` -> `merge_conflicts` | operator -- internal/api/resolve_undo_authority.go, internal/mergeflow/resolve.go |
| `resolve_resume_run` | `resolving` -> `implementing` | system -- internal/mergeflow/resolve.go |
| `resolve_success` | `resolving` -> `pr_open` | system -- internal/mergeflow/resolve.go |
| `resolve_success_no_pr` | `resolving` -> `ready_to_merge` | dynamic -- name referenced in dispatch code; dispatched as a variable (e.g. a generic /transition route) |
| `resolve_test_failed` | `resolving` -> `merge_test_failed` | system -- internal/mergeflow/resolve.go |

<!-- END GENERATED: entity-state-contracts -->

---

## Identity and authorization

Solo and team deployments share these workflow semantics. Team-mode operator
mutations require the item's owner, and explicit assignment is open-grab. An
unassigned item does not run in either deployment: every request that would
start or continue its work is refused naming `hashd assign`, and a close first
assigns it to the person closing. `hashd unassign` is a team-server command and
is refused while the item is in flight. While a story is planning (`queued` or
`drafting`: a first draft waiting for its slot, a planning retry, or a reserved
attempt before its agent starts) its owner does not change, because planning
runs for the owner it was dispatched for: takeover and assignment to another
person are offered unavailable and refused, and assigning the current owner
again still goes ahead. To hand it over, wait for planning to end, or Cancel
where it is offered, assign once the cancel has succeeded, then Reopen a
cancelled first draft or Retry a cancelled planning retry. Assignment changes responsibility, not
execution or content ownership. Internal and agent-telemetry exemptions, bootstrap identity,
transport and token rules are in the [server security model](docs/REMOTE.md#server-security-model).

Runner registration is independent of story/run state. Solo has only the
server-provisioned local runner; additional remote runners require Team.
Registration, project grants and a check-in neither dispatch work nor create
a run or restart hold. The [runner registry](docs/ARCHITECTURE.md#runner-registry)
records authority and observed connection facts; command placement and
assignment lifecycles are separate work.

## Modes

| Mode | Flag | Description |
|------|------|-------------|
| **supervised** | `--supervised` | Stops for approval after every micro-commit, and at merge |
| **gatekeeper** | `--gatekeeper` | Auto-continue commits if confident; human decides final-review concerns and merge (default) |
| **autonomous** | `--autonomous` | Auto-continue commits; human decides final-review concerns; no local-merge confirmation |

All modes require an operator decision on final-review concerns and stop on
unresolved failures. FIX commits use the same bounded retry loop as other commits.
Autonomous also permits pushing commits to an
open PR and skips local-merge confirmation; finishing a run does not dispatch a merge.

Mode is set per-project via `hashd project interview` or `config.yaml`.
Override per-run: `hashd run --supervised`, `hashd run --gatekeeper`, or `hashd run --autonomous`

### Confidence Scoring

AI reviews include a confidence score (0.0-1.0) that influences auto-continue decisions:

| Range | Meaning |
|-------|---------|
| 0.9-1.0 | Highly confident - solid code, well-tested patterns |
| 0.7-0.9 | Confident - standard implementation, minor concerns |
| 0.5-0.7 | Moderate - some uncertainty, review recommended |
| 0.0-0.5 | Low - significant concerns, human review required |

The decision runs on the server (`DecideHumanGate`) from what the cycle reports: the latest review's verdict and confidence, the red-test state, and the build-owned edits the review stage read in the checkout on the story's runner. It reads no worktree itself. A decision that cannot be made (an activity error or a panic) parks at the gate with "Could not decide the human gate: <the attempt's own message>" as its cause (the whole error follows it in the park's events), so the failure is a durable, entity-linked record and approve and reject are offered (version `gate-decision-failure-parks`; a history before it ends the run failed).

---

## Agent execution contract

Stage shapes declare write and shell permissions; enforcement depends on the
selected harness. Unsupported controls are limitations, not proof of equivalent
isolation. See [permissions and enforcement](docs/AGENT_MANAGEMENT.md#agent-tool-permissions).

Retries preserve the stage's policy. A missing session permits one fresh
fallback; API rejection, exhausted context, authentication and usage-limit
stops follow their own recovery rules. Agent transport retries and stage-level
semantic retries do not multiply. Fresh/resumed calls share the base stage's
timeout. See [invocation and retry contract](docs/AGENT_MANAGEMENT.md#agent-contract)
and the [deadline inventory](#deadline-inventory).

Sign-in failures retain the server-authored Diagnostic through stage results and
failed-run records, including the selected runner/account and recovery method.
A failed cycle carrying that Diagnostic reports result-write or notification
failure explicitly; its parent does not replace it with a second closure.

### Agent Contract

[Invocation, output, session and retry contract](docs/AGENT_MANAGEMENT.md#agent-contract); which session a retried agent resumes: [Session persistence rules](docs/AGENT_MANAGEMENT.md#session-persistence-rules).

#### Per-shape table

[Default-stage and reassigned-shape message attribution table](docs/AGENT_MANAGEMENT.md#c2-detail-message-attribution).

### Stage-agent roles

Which agent, model and effort a stage runs is configuration: [Per-stage assignment](docs/AGENT_MANAGEMENT.md#per-stage-assignment), [Bulk assignment by role](docs/AGENT_MANAGEMENT.md#bulk-assignment-by-role) and [Per-stage models](docs/AGENT_MANAGEMENT.md#per-stage-models).

## Phase 1: Planning

Connector planning inputs are captured before routing/refinement under the
existing story content owner. Retrying that owned execution reuses its complete
captured input; a later owned edit may capture a new version without deleting
prior evidence or unrelated links. Capture failure uses the planning
failure/recovery path and preserves the operator's submitted input.

### Three Paths to Stories

```mermaid
flowchart TD
    A[hashd plan] --> B[hashd watch suggestion claim]
    A --> C["hashd plan story '...'"]
    A --> D["hashd plan bug '...'"]
    B -->|"REQS: WIP (mandatory)"| E[Story\nfeature or bug]
    C -->|"REQS: check (high conf)"| E
    D -->|"REQS: rare (behavior delta)"| E
    E --> R["Refine & Scope\napprove / edit / descope / split"]
    R --> F[Breakdown]
    F --> G[Implement]
    G --> H["Update SPEC\n(feature: always, bug: if delta)"]
```

### Tech Tree (auto-chained after discovery)

A rejected discovery batch leaves existing suggestions intact. Its failure
notice and `hashd plan status` link to the complete diagnostic with the originating
suggestions and dependencies. Use the linked `hashd show-prompt` command to inspect
it; `hashd plan discover` generates a new batch, rather than editing the unsaved one.

`hashd plan` runs two phases. Phase 1 (discovery) produces actionable suggestions safe to start against current `main` — the same numbered list operators already know. Phase 2 (tech tree planner) auto-chains immediately after, projecting the near-future structure: tech tree suggestions that depend on in-flight stories or actionable suggestions.

The main planner stays conservative: never surfaces work that depends on in-flight stories (their code isn't on `main`; an implementer would build against a foundation that doesn't yet exist). The tech tree planner is where that projected visibility lives.

**Lifecycle:**

```text
[Human] $ hashd plan
         |
         v
  Clear the displayed suggestions while discovery runs
         |
         v
  Phase 1: discovery
         |  status: "Discovering..."
         v
  Actionable suggestions populate at top of panel
         |
         v
  Phase 2: tech tree (auto-chained)
         |  status: "Computing tech tree..."
         v
  Projected dependents fill in under suggestions and in-flight stories
         |
         v
  Done
```

**Reads:** before reading REQS, discovery brings the REQS checkout up to its remote with the same best-effort sync the REQS writers use, under the REQS lock, and releases the lock before the agent starts. The prompt's REQS and the working tree the agent inspects both come from that synced checkout. A REQS repo with no remote configured is read as it stands. When the checkout cannot be brought current (a failed fetch or pull, a fetch killed by `git.network_timeout`, a rebase in progress, unpublished commits, or a checkout on no branch or off the default branch), discovery stops before it reads REQS, prepares sources or runs the agent, leaves the project's suggestions unchanged, and records a failed run whose Diagnostic names the checkout, the git cause and the step that fixes it; `hashd plan status` shows that Diagnostic whole. When git reports that origin has no copy of the default branch the checkout is on (`couldn't find remote ref`), the Diagnostic says "Branch <branch> is not on origin (<repository>)", with the repository's URL shown without credentials. Its steps are, in order: push that branch to origin by its full ref, or set `default_branch` to a branch published on origin that contains REQS, then restore origin's default fetch refspec in the checkout (`git remote set-branches origin '*'`, which a single-branch checkout needs to stop fetching the missing branch), fetch origin and check that branch out; then `hashd plan discover`. A checkout parked off the default branch keeps its checkout step instead. After that sync, discovery checks the REQS it read for WIP markers of terminal stories and records any it finds as a `discovery.reqs_stale_markers` Diagnostic in `warnings` on the run's completion or failure record; `GET /plan/status` serves it and `hashd plan status` prints it under the run. A run that stops on a failed sync makes no marker judgment, and the `hashd plan discover` dispatch reports no markers. This sync and read apply only in `repo` and `local`: `external` hands discovery the team's `spec_paths` instead, and `none` refuses it ([Spec Mode](docs/REQS.md#spec-mode)).

**Concurrency:** discovery and tech-tree generation share one per-project workflow.
A second discovery dispatch while that workflow is open is refused; it does not
cancel and replace the first. The discovery endpoint clears the in-memory tech
tree before attempting dispatch, so even a refused duplicate can clear that
projection. There is no separate operator cancellation of phase 2.
While any suggestion is still being drafted into a story, the discovery
endpoint refuses the dispatch with a 409 Diagnostic sourced
`dispatch.discovery_drafting` and dispatches nothing; the operator retries once drafting finishes. The workflow repeats the check before its agent runs, so a
suggestion claimed after the endpoint's check ends the run as failed.

**Replacement:** a validated discovery batch replaces the project's available
suggestions; already-claimed suggestions are retained. A rejected batch preserves
the previous suggestions. Tech-tree projections are
in-memory and cleared when discovery is requested. They are regenerated from
the accepted batch and in-flight stories.

**Session reuse:** the tech tree agent reuses the discovery agent's session via the session-resume primitive (same mechanism used by `review_resume`). Avoids reloading project context twice.

**Agent boundary invariant:** tech tree output never reaches any agent. Implementer, reviewer, breakdown, planning-edit, refinement — none receive tech tree content in prompts, context, or any other input. The boundary is enforced by a test fixture; adding tech tree data to any agent input is a test failure.

### Planning entry points

Suggestion claims for origins that require anchoring create stories tied to their
REQS regions. Direct feature and
bug intake can draft without REQS; matching requirements are annotated when the
planner identifies an applicable region. A draft can be edited or scoped before
acceptance; acceptance permits execution and breakdown. See the [planning walkthrough](docs/walkthrough.md#2a-generate-a-story-the-spec-driven-path).

### Questions and Answers

A question is one row in `clarifications` (a CLQ). Either the planner asks it
about a story (`story_number` set), or the implementer asks it during a run
(`workstream_id` set).

| | Planning question | Runtime question |
|---|---|---|
| Asked | All at once, in the planner's structured output, during planning or an edit | As a batch in `clarifications_needed`, blocking the current micro-commit |
| States that take an answer for the whole set | `draft` or `pending` (`approved` for a breakdown decision), whatever a linked workstream does; a `pending` story lands back in `pending` | `active`, `implementing` or `awaiting_human_review` |
| Answering the set | Dispatches a story edit, then marks the captured questions answered. A refused dispatch leaves them pending; a mark that fails afterwards reports that the edit is in flight | Saves the answers, then dispatches a run, so the resumed run cannot block on them again. A refused dispatch leaves them saved |
| Answering one | Saved first. The last blocking one dispatches the edit with the round's saved answers; a refused dispatch says the answer is saved, and an edit retries with it | Saved; dispatches nothing |
| Read by | The edit's planner | The next implement prompt |

The planner receives the current round's saved question and answer pairs,
however they were answered. Older rounds stay in the database; the story content
is the planner's source of truth for them. There is no limit on rounds. Story
ownership, drafting protection, workflow singletons and the PM and REQS locks
apply to every answer. Any other state refuses, naming the command that applies.

A story's question read and its linked workstream's return the same combined
set; a standalone workstream's returns its own. Under either name, pending
planning questions are answered before runtime ones, and one answer takes one
path. A linked or held workstream and its verdict gates do not block planning;
the guards that do apply refuse without falling through to implementation. With
no planning question pending (owed verdict-gate records aside; standing verdict
gates hold), either name takes the workstream path. The advertised `answer`
actions follow the same decision.

Links from a question to its story store the story's number within the row's
project, and counts, lists, superseding, applied stamps and edit restoration use
it. Unresolved text, blank, unknown and deleted targets included, stays recorded
and never becomes a match on read. Arc operation and execution bindings keep the
exact IDs of the operation and the asking attempt.

**Questions whose answer runs something.** Both routes, for the entity and for
one question, run the same operation:

| Kind | Operation |
|---|---|
| `breakdown_proposal` | `yes` applies the split transactionally; `no` rejects; other feedback requests a revision. An Arc-shaped proposal's `yes` requests an Arc proposal instead. |
| `repository_proposal` | `yes` moves the story to the proposed repository, `no` keeps it; either plans it again there. Any other answer is refused. |
| `breakdown_refused` | `proceed` prepares and resumes breakdown; `hold` records the decision and leaves it stopped. |
| `requirements_conflict` | Dispatch the amendment deriver with the ruling; the question remains pending until the workflow records its outcome. |
| `ac_edit_proposal` | `yes` dispatches amendment apply; `no` closes the proposal and resumes with the ruling as guidance. |
| Judge `CANT_TELL` | Run the selected existing run, replan or close command, preserving that command's guards and complete refusal. |
| `merge_gate_recovery` | Dispatch the recovery-answer workflow; FIX generation stays outside the request. |

A numbered option resolves against the handler's own words (`yes`/`no`, or
`proceed`/`hold`); one it does not support is refused before anything is saved.
A story set that mixes a breakdown proposal with other questions is refused whole; answering the proposal by its ID addresses it alone. An Arc-shaped one may stand beside ordinary questions, but not beside another executed decision. Workstream breakdown and
amendment decisions refuse a mixed set too. A recovery answer targets only the
recovery question, leaves ordinary ones pending, and never falls through to
plain feedback in another state or beside another executed decision.

**Split proposals.** A `breakdown_proposal` links its source story by number
(`data.source_story_id`). It is inserted only if the story's content hash still
matches the content it was planned from and the content is not locked; otherwise
none lands and the split fails with `plan_split.source_changed`. The same checks
refuse, at apply, a proposal whose story changed since. An ordinary split holds
no story ownership; the content hash is its whole fence.

**Arc-planning questions.** An Arc proposal planner stores its questions as
story questions bound to the asking attempt (`arc_operation_id`,
`arc_execution_id`), answered on the same two routes. The answer is input to the
planner, saved as typed: it decides no proposal and starts no story edit. The
one that completes the round resumes that attempt as a new `resume` attempt (see
**Arc proposal**).

#### The requirements a draft claims

Discovered stories (`discovery` and any other origin that must anchor) require a
REQS region. Ad-hoc stories (`manual`, `bug`, `split`, `tracker`, `deferred`,
`chat`, and legacy origins) may be planned and edited without REQS; they may omit anchoring,
but supplied annotations still undergo normal validation. A connector-imported
suggestion claims as `tracker`. A `planner`-origin suggestion (a planned story's
deferred work) records whether that planning anchored the story in REQS: one
whose story did not, or one deferred before that record was kept, claims as
`deferred`; one whose story anchored claims as `discovery`. No synthetic
requirements file is created.

A drafting or editing story, discovered or ad-hoc, may narrow the one REQS
region it claims to its own portion. With `reqs_annotations` claiming exactly
one region, the planner returns a `reqs_scope`: `retained`, the text the story
keeps, and `excluded`, the text that goes back into REQS, unclaimed, right
after the region, edited only for syntax, grammar and continuity. Its `source`
is the server's, the region as the apply marked it. The scope passes the check
a split's scope does (`plansplit.CheckReqsScope`: both parts non-empty,
`retained` unlike the source, no WIP markers) before the marking commit, so a
failed check writes nothing and the planner retries. Drafting still writes
only the markers. The scope is stored on the story (`story_data.reqs_scope`).
A later planning or edit replaces it, and one without a scope removes it.
Approving the draft (`hashd approve`) writes it through a split's own narrow
(`reqs.ReconcileSplitScope`), in a split's order. A scope REQS no longer matches
(`approve.reqs_scope_changed`) is refused before anything is written; the
approval then commits, refusing a draft that moved on or whose scope an edit
replaced; only then is the narrow written, so an approval refused at its commit
has written nothing. The narrow is recorded as the approver's and keyed by the
scope's content. A narrow that fails after the commit
(`approve.reqs_scope_unwritten`) leaves the story approved with the scope kept,
and approving it again finishes the write; the scope is removed once REQS holds
it. Until then the story does not start implementation (`start_impl`'s guard
`story_reqs_scope_written`). The raw `accept` transition
refuses a draft with a scope (`approve.reqs_scope_pending`), and a split of the
story, an Arc decision among them, removes it. An Arc and a story under Arc review
never narrow. Deferred
work whose requirement text lies inside the claimed region goes to `excluded`,
so the archive's burn of the story's region leaves it in REQS.

### Story Scope Management

What each scope change does to the story's claim on REQS, stage by stage, is in [docs/REQS.md](docs/REQS.md#a-storys-claim-stage-by-stage). The rule every change to requirement text follows, a minimal edit that a person approves, is [there too](docs/REQS.md#the-rule-for-changing-requirement-text).

Descoping removes a criterion from active acceptance criteria and excludes it
from implementation. When an editable story claims REQS text, descoping
starts the edit workflow with `pm_criterion_return` settings and
credentials. Its draft waits for approval to return the prose and record the
outcome (`recorded` or `no_text`). Ordinary edits use `pm_edit`. The selected
stage stays with sequencing (`pm_criterion_return_resume`), retries, session
recovery and replacement attempts, including their usage and transcript records.
Merge finalization preserves deferred criteria with
no recorded outcome in REQS with their source story's provenance after burning
its WIP sections. See [scope commands](docs/walkthrough.md#adjust-story-scope).

After planning or editing stores a result, autonomous size-offer failures keep
that result intact and record their originating Diagnostic for the operator.
An action that consumed the offer but could not confirm its start records a
failure without retrying the action. Retrying its record never retakes the offer;
ordinary success still retires the earlier size-offer failure.

Splitting has two paths:

- Agent proposal mode asks the `plan_split` stage to propose a narrowed parent
  story plus dependent sub-stories. The proposal lands as a `breakdown_proposal`
  clarification; the operator approves, rejects or requests revision before
  anything is applied. The proposal is anchored to the story's content hash,
  which is checked when the split plans, again when its proposal is inserted
  (in the insert's own transaction), and when it is applied. A story whose
  content changed while the stage ran, or whose content is locked by then,
  gets no proposal: the split fails with `plan_split.source_changed`, and its
  failure notice on the story names which and when to request the split
  again. The content hash is the whole fence: an ordinary split holds no
  lock, hold, stage or story field, because it reads only its own story, the
  codebase and existing titles, replans nothing else, and already runs in the
  project planning slot. A split that autonomous mode itself requested to
  take a size offer (SPEC "Story Size Estimate") is accepted as soon as it is
  proposed, through the same answer path ("yes"); any other question the story
  has pending is left for the operator. When that split comes back Arc-shaped
  (below), the same "yes" requests an Arc proposal of the story instead of
  applying the split, and the story's plan-split notice says so; a refused Arc
  request is recorded on the story and leaves the proposal pending. A split an
  operator requested waits
  for their answer in every mode. The server, not the planner, judges whether
  a split is Arc-shaped: when it records a proposal it counts the distinct
  dependencies between its pieces -- the narrowed source story (`STORY-PARENT`
  or the source's ID) and every sub-story -- ignoring any dependency on
  something outside the proposal, such as the source's own `depends_on`. At 3
  or more the proposal is recorded Arc-shaped: its question offers the Arc
  route instead of applying the split, and its context names every piece and
  every counted dependency, with each dependent piece's problem statement
  verbatim. Recording it changes nothing else -- no status, Arc proposal or
  story. A revised split is judged afresh. A child of an Arc is never
  Arc-shaped, since an Arc never contains an Arc: its proposal stands whatever
  its count, and its pieces are created in that Arc. A `breakdown_proposal`
  marked Arc-shaped takes the same answers with different meanings: yes requests an Arc
  proposal of the source story, through the same path and eligibility as
  `hashd story arc`, and applies no split; no rejects it; any other text asks
  for a revised split. An Arc request refused before it is reserved leaves the
  proposal pending with nothing written; once reserved, the proposal is
  answered, and a failed or unconfirmed start is reported whole.
  When more than one repository is writable (`primary` or `active`, as
  `pm.RoutableRepos` lists them), the split and Arc proposal planners, initial
  and revised alike, are shown the writable repository names and set every
  sub-story's or child's `target_repo` to one of them. Where the required
  changes span several writable repositories they propose one piece per
  affected repository whatever its size, each requested criterion in exactly
  one implementing piece; reads alone do not count. An ordinary split's
  narrowed source keeps its own target, and an Arc keeps the whole feature's
  criteria while its children carry the implementation. A size-driven split may
  still put several pieces in one repository. The server refuses a proposal
  whose piece has a missing, null, blank, unknown or non-writable target before
  storing it, naming each such piece, so no piece silently inherits the
  source's repository: an ordinary split's refusal comes after the
  insert-time source checks, and an Arc attempt's is its planning failure; an
  Arc answer that asks questions is not held to targets. With one writable
  repository nothing about targets is shown or checked, and a piece without a
  target inherits the source's.
  Accepting a split proposal, by the operator or autonomously, and applying an
  approved Arc proposal recheck every story the decision leaves to execute --
  the narrowed ordinary source and each piece, never the Arc itself -- against
  the repositories as they stand, as a run routes them: a piece lacking a
  writable target, or a story whose repository is no longer writable, refuses
  the decision naming it, and nothing is applied.
- Deterministic indices mode preserves the surgical workflow: selected
  acceptance criteria are extracted into one new `draft` sibling story and
  applied directly.

**Delivery branch preview (operator action, read-only).** Before a split's
delivery on a shared branch is confirmed, the decision's caller can preview
the arrangement: `POST /stories/{id}/delivery-preview` takes the branch
exactly as it would be named and the decision under review -- `split`, the
manual criteria-and-title split, with the selected 1-based criterion
positions and the new story's title; `breakdown_proposal`, the affirmative
answer that applies a pending breakdown proposal, with the proposal's
clarification ID and the answer exactly as it would be submitted; or
`arc_proposal`, the approval of the story's stored Arc proposal, with the
reviewed proposal's execution (`arc_execution`: the story's
`arc_proposal.history.proposals` entry whose outcome is current) -- and
answers with where to watch
-- the story's `deliverypreview:{project}:{number}` workflow, which survives a
disconnected client. The preview is bound to the decision as reviewed: the
branch, its own inputs, the source story's snapshot (`reqs.SplitSourceHash`)
and, for `breakdown_proposal`, the clarification's identity and data
snapshot; a story that changed since dispatch refuses the
preview as the run's own outcome, and nothing is reported as previewed; so
does a story whose split is no longer admitted (locked by a running edit,
say), its refusal carried whole rather than as a defect; so does a proposal
gone, answered or replaced, or one whose REQS narrowing REQS as it stands
no longer takes (the application's own `reqs.CheckSplitScope` refusal) --
the preview is refused without answering the
clarification or applying any change, and the pending answer stays pending.
An `arc_proposal` decision is bound to the reviewed execution instead of the
source snapshot: a source edited since the proposal was planned leaves it
approvable, its staleness advisory, so it leaves it previewable, while a
proposal replaced by another execution's -- a superseded decision -- or one
already applying or approved refuses the preview, before dispatch or as the
run's outcome, with nothing approved, retyped or created. It is admitted by the
approval's own pre-write rules -- the resolver the approval's write runs under,
the story's open content questions, a readable project mode, and no open Arc
decision workflow -- never by the approval's applying write.
The answer is read with the same interpretation the answer route applies,
labelled blocks stripped and options resolved: only an unconditional yes that
applies the proposal has a delivery to preview. A rejection, a revision, an
unsupported selection and an Arc-shaped yes -- which requests an Arc proposal,
the separate Arc-shaped answer's own route, applying nothing -- are each
refused naming what the answer would do instead, and an Arc-shaped proposal
withholds the story's preview row outright. The
route settles at once every refusal that needs no remote -- the decision's own
admission (the split admission the manual split uses; the answer admission the
proposal's individual answer uses, `ClarificationAnswerRefusal`), an invalid
selection or non-applying answer, a result no
repository is routed to, and a preview already running (the story's
`preview_split_delivery` row in `available_actions` follows the decision it
would run -- the manual split's admission with no proposal pending, the
pending proposal's answer admission with one, the `approve_arc_proposal` row
of the same read while an Arc proposal holds the story (its open-run probe
shared, and offered only while that approval would apply a ready proposal,
never as the retry of one already applying), and withheld while one
runs, its outcome row written before the close included, since a start
against the still-open singleton would fail anyway) -- and takes no
workstream execution claim and supersedes nothing, pending usage-limit
retries included: it is a read, not a mutation, even at its loader. The story
detail read (`hashd show`) reports a confirmed running preview as the story's
work in flight: the row, the activity flag and the failed-preview fold read
one probe observation -- the same request-scoped publish probe -- and an
unread probe withholds the row fail-closed while presenting no activity,
since it is no evidence a preview runs. The workflow resolves the stories the decision would leave -- the
narrowed original under its own ID, the proposed stories distinguished by
their keys (for an Arc approval only its children, each under its proposal
key: the source becomes the Arc, which runs nothing, and each child is typed
and targeted as the application gives it once the source is an Arc), projected as the apply leg would create them (the same
normalization, the breakdown proposal decoded as stored), while the decision binding keeps the inputs as supplied --
with the repository each would run in, routed as a run routes it, following
each child's explicit or inherited target, including
the tracker record that applies to each, and groups them by repository; a
repository's integration branch is its own default before the project's. It then checks each participating
repository once, outside story-write transactions: the branch is validated as
a literal branch name before any authenticated remote access, then read on
origin with the requester's credentials -- a branch origin has is reused, a
confirmed-absent one would be created from the repository's integration
branch, whose exact origin ref must be present; an indeterminate read, a
credential refusal or an unavailable source refuses, and no local tracking
ref stands in for origin. The preview is all-or-nothing (the first refusal
fails it), the decision is resolved again before success, and nothing is
written to any branch, story, decision or assignment. A preview cancelled
through the flow-run cancel path still records its ending, titled as
cancelled, through a disconnected context: the execution never closes with no
story-linked outcome at all. The run's close is announced with one live
`story_changed` frame, re-armed at restart, as a note retry's is -- the frame
that tells the surfaces that refreshed on the outcome row's own publication,
while the run was still open, to re-read and find the row offered again. Progress rides `delivery_preview` timeline rows
naming the repository and branch; the outcome is a `delivery_preview`
operation_result on the story -- the whole preview as its data on success, a
failure standing as a current error -- and either emits `story_changed`. A
success retires nothing else: the preview read origins and wrote nothing, so
it is no evidence that a tracker link or another story operation recovered,
while the preview's own outcomes replace one another.

**Confirmed split delivery (manual split).** `hashd story split STORY-xxx
3,5 -t "Title" --base feature/cart` names a shared delivery branch for the
narrowed story and the new story. Without `--base` the target the story
carries is inherited: its individual Run choice, else its assignment
(`storyCarriedDeliveryBase`, served as `delivery_target` on the detail read);
a configured default branch or a workstream's recorded base is never
inherited. With neither, a terminal run without `-y` offers the project's
`suggested_feature_branch` (served only while `auto_feature_branch` is on) to
accept, replace or decline; declining, an unattended run and `-y` never select
it, and the split keeps its ordinary delivery. Naming a branch does not depend
on `auto_feature_branch`.

With a target, the CLI previews it (`decision: split`, above) and prints the
whole arrangement -- every story with its repository, and each repository's
reuse, or creation with its verified integration branch -- before it asks.
Creating a missing branch needs ordinary confirmation: yes at the prompt, or
`-y`; reuse needs none. Without a terminal and without `-y` a creation is
refused, saying how to confirm, and declining creates nothing and leaves the
split unapplied. Confirmed, the CLI creates the branch on each repository the
preview found missing it, `POST /projects/{name}/repos/{repoName}/branches`
with `{"branch": ...}` only, then applies the ordinary split. Unattended:
`hashd story split STORY-0054 3,5,7 -t "Cart" --base feature/cart --yes`.

The branch route checks the name as a literal branch name and refuses a
reference or ignored repository. It reads origin with the requester's
credentials (`mergeflow.ReadOriginBranch`): a branch origin has is left
untouched, and a read that does not answer refuses. A missing branch is
pushed from the tip of the repository's integration branch on origin
(`reqs.ResolveRepoDefaultBranch`: the repository's default before the
project's) under a lease that refuses an existing ref, so a branch created
meanwhile is never moved, and is read back on origin before its outcome is
recorded. The route refuses an unknown or read-only repository and an empty
name at once, then starts the repository's `repobranch:{project}:{repo}`
workflow -- one at a time per repository, a second start refused -- and
answers with its `flow_run_id` and `execution_id`; a client that hangs up does
not stop it. The workflow checks again that the repository is registered and
writable before it reaches origin, refuses a credential failure with the
credential's own sign-in steps, posts `repo_branch` progress rows on the
project as it reads and creates, and records its outcome under the execution
-- created, already there, refused, cancelled, its worker lost, or failed,
with its Diagnostic -- as a project-level `repo_branch` operation_result,
which the CLI awaits over the event stream before it splits. An interrupted
creation may have left the branch on origin; creating it again leaves that
branch untouched.

The split takes `base` as its only addition and applies synchronously
through the ordinary guarded write, assigning the narrowed story and the new
story in the same transaction (`assignSplitDeliveryBase`): a named base
supersedes their individual choices, while without one the split carries
the source's target on and leaves them. A split refused or never sent after
branches were created leaves them on origin: splitting again previews them as
reused and needs no confirmation for them.

An answer on a story's pending breakdown proposal takes the same
preparation, on the story or on a workstream whose answer the server routes
to it (the snapshot's `answer_routes_to_story`): `hashd answer STORY-xxx yes
--base feature/cart [-y]`, or with no `--base` the target the story carries,
else on a terminal without `-y` the suggestion offered as the split offers
it, previews the proposal (`decision: breakdown_proposal`), confirms and creates
missing branches as above, then sends the answer, with `base` as its only
addition when named (`POST /stories/{id}/answer`, `POST
/workstreams/{id}/answer`), assigned as a split's named base is. Whether the
answer applies the proposal is the server's reading: beside a target not
named with `--base`, an answer the preview refuses as applying nothing
(`story.delivery_preview.answer_not_applying`, judged before a running
preview's refusal) is sent without preparation.
The routes refuse a base beside any answer that does not apply an ordinary
breakdown proposal -- a rejection, a revision, an Arc-shaped proposal's yes,
other story questions, a workstream's own questions -- before anything is
written (`answer.base_without_breakdown`); a held workstream's leftover
question does not refuse it. Repeating an accepted answer with its base
finishes an owed REQS write and assigns nothing again.

Approving a ready Arc proposal takes the same preparation: `hashd story arc
approve STORY-xxx --base feature/cart [-y]`, or `hashd approve STORY-xxx`
with the same flags, or with no `--base` the target the story carries, else
the suggestion as above, previews the current proposal (`decision:
arc_proposal`, its `arc_execution`), confirms and creates missing branches,
then approves with `base` as the approve body's only addition (`POST
/stories/{id}/approve`). The applying write records the base on the
operation (`arc_proposals.delivery_base`), and every `DispatchArcDecision`
run of it assigns that base to every child, never the Arc, as a split's
named base is. Only a ready proposal is previewed: retrying an application
that stopped applies the recorded base, readied before the first approval
was sent, and a retry naming another base is refused unwritten; an approved
Arc's replay assigns nothing again. Every other approval, the workstream
route's included, and `--force` refuse a base before anything is written
(`approve.base_without_arc`).

Whether an answer to a pending breakdown proposal applies it is the server's
reading: a preview of an answer that applies nothing is refused as
`story.delivery_preview.answer_not_applying`, and that answer is sent as an
ordinary one, creating no branch. An answer carrying `base` goes through
`POST /stories/{id}/answer`, or the workstream route, with `base` as its only
addition. An owed split's recovery, the workstream's `answer` choice that
repeats the accepted answer, needs no preview and no base and assigns nothing
again.

Run creates no missing branch and
retargets no workstream. hashd does not QA the shared branch, open or merge
its integration PR, monitor it or clean it up; that integration stays the
customer's.

Only the Arc proposal operation plans an Arc's children. A split of an Arc,
agent or deterministic, is refused (`story.split.arc`), including when applying
a proposal generated before the story became an Arc, and both answer routes
refuse an answer to a `breakdown_proposal` on an Arc, whatever its text, before
anything is written. Requesting an Arc proposal by any entry supersedes the
story's pending split proposal, which stays in the story's history marked as
superseded by the Arc proposal. Add individual stories with `hashd plan story
"..." --arc <ID>` instead. A story within an Arc can still be split into child
stories in the same Arc; Arcs themselves never nest.

Refine planning and every edit give a size estimate (`size_estimate`: a verdict
of `fits`, `split` or `arc`, the concerns behind it and the suggested pieces),
judged quickly against the project's story size threshold,
`workflow.story_size_guidance_loc` (default 2000 lines added plus deleted;
resolved defaults < system < project, where an unusable value falls back to the
next lower layer). Bundling is a split reason alongside size: a story whose
description or criteria list two or more independently deliverable features
gets `split` (or `arc`) whatever its size, and `fits` with a `reason` saying why
the features are inseparable when they cannot be delivered separately. When
more than one repository is writable (`pm.RoutableRepos`), the same pass, fresh
or resumed, keeps the complete requested scope and also judges where the
changes land: required changes in several writable repositories get `split` (or
`arc`) with one suggested piece per affected repository, each piece's work
named, whatever the size or bundling; reads alone, and changes in one
repository, are sized. When none of those changes is in the story's
own repository, the verdict is `arc` if the story could become an Arc (in no
Arc, not one, no workstream: the Arc request's rule without its lifecycle
check); otherwise it is `fits` with an open question asking the operator to
correct the target repository, and nothing is narrowed, retargeted or created.
An existing Arc gets no such rule: it executes nothing, and its estimate is
never acted on.
These verdicts are offered, confirmed past and taken autonomously exactly as
any other. The stored estimate describes the story as last planned:
planning and an edit store it, a direct operator edit of
the story's fields or criteria leaves it unchanged, and every other content
write deletes it. It never blocks acceptance, changes stage or raises a
clarification. Split and Arc proposals receive the same advisory threshold when
proposing pieces: the planner aims for children, and in an ordinary split the
retained parent, that fit reasonably within it, and the proposal carries no size
field. This is advisory story sizing; it does not measure Git changes or impose
per-microcommit size limits.

**Size offer (operator action).** The story's read carries `size_offer` when
the estimate offers an action the server would admit right now: a split for a
`split` verdict (and for an `arc` verdict on a story already in an Arc, whose
pieces stay in that Arc), or making the story an Arc for an `arc` verdict on a
story in no Arc. The offer follows the action's own refusals, so it is absent
while the story's content is locked, a hold stands, the story is an Arc, a
split proposal awaits review, or a split is being planned. Taking it for a split requests the planner's
breakdown proposal, reviewed with `hashd answer` like any other; for an Arc it requests an Arc proposal (`request_arc_proposal`, below). In autonomous mode the server
takes the offer itself after a planning or edit write: a split as the press
does, its proposal accepted once it lands, and an Arc as a
`request_arc_proposal` request, which holds the story in `arc_proposal` with
its type unchanged until a proposal is approved. A request refused before it
reserves the operation is skipped. Once it reserves, the take is taken
whatever became of the start (failed, unconfirmed, or cancelled meanwhile):
its `size_offer` record names that outcome and carries the request's
Diagnostic whole, and it is never retried. A story that stored a
`breakdown_recommended` before this keeps it, shown under Split Recommended,
until its next planner write.

**Named-watch Stories stop for human approval.** A Story a named project
watch created (docs/CONNECTORS.md, **Named project watches**) carries
`human_approval_required` in its data from its creation, so the mark stays
with the Story through every planning round, resumed planning included, and
through later edits or removal of the rule. After each planning or edit write
of such a Story, autonomous mode takes no size offer of it: the offer stands
for a person, and the planned draft waits at `draft` for a person's approval
(`accept`) on every project, as in supervised mode. A named watch never
accepts a Suggestion, approves a Story or starts implementation. Personal
watch stories, every other Story and the project's autonomy setting are
unchanged.

**Dependency editing (operator action).** One request changes a story's present prerequisite list; a dry run reports what applying would do and changes nothing. The server validates the whole resulting list
(existing, same project, not abandoned, distinct, no self, no cycle -- a story
may keep an abandoned prerequisite it already lists, which counts as
nonexistent), then:
a draft or draft_failed story with an unfinished prerequisite moves to
`pending` and replans once they are implemented; a pending story whose
prerequisites are then all implemented or abandoned -- an emptied list included -- is
released to `queued` and replanned now; an approved story may lose prerequisites or gain
implemented ones, never an unfinished one, and does not move. An Arc records
any valid edit, an unfinished prerequisite included, and never moves: an Arc
is approved, and completed, only once no prerequisite is active -- each is
implemented or closed (abandoned); an id naming no story, a blank entry or an
unreadable list holds it back -- and it is never parked for planning. Queued, drafting, editing, revised, implementing and later stories are
refused, as is a stored list that cannot be read. The story read lists each
dependency with its state, and an `edit_dependencies` row says when editing
is offered. An edit changes the present list only (DEP-2026-10-01-R1): nothing
records who set an entry, and a later planning run starts from the current
list and may reassess it. A story can also be given prerequisites when it is created: they are validated the same way, recorded before planning starts, and the
story's first planning run starts from them; it waits in `pending` while one is
unfinished.

Agent-created split sub-stories start in `pending` when they depend on the
parent or another sibling. When every dependency reaches `implemented`, the
server transitions each pending sub-story to `drafting` and dispatches planning
so it redrafts against the current codebase.

An Arc's children are planned, not drafted from the proposal's sketch, outside
supervised mode: a child that waits for nothing is created `pending` with an
empty recorded `depends_on`, and the approved Arc proposal's release leg runs
one stranded-pending recovery pass that releases it into
planning at once, through the planning slot. The recovery scan releases a
pending story with an empty list only when it is an Arc's child, so a story
from before `depends_on` existed, whose column defaulted to `[]`, never
releases. In supervised mode the child starts as a `draft` for the operator.

#### Descoped Criteria Lifecycle

See [docs/REQS.md](docs/REQS.md#descoped-criteria-lifecycle): what descoping a criterion does to the story and to REQS, at each stage.

---

## Artifact Edit Locks (REQS / SPEC)

See [docs/REQS.md](docs/REQS.md#artifact-edit-locks-reqs--spec).

---

## Phase 2: Implementation

The implement stage returns an agent's linear, unpublished commits to staged
changes before handling failure, fallback, clarifications or already-done output.
Existing artifact guards,
tests, review and the Hashd commit stage then run normally. Rewritten history,
published commits or an unverifiable publication check stop the stage with the
work preserved; they are not permission to bypass review. A private workstream
checkpoint survives interrupted runs. Preflight reconciles it before selection
or gate re-entry, and activity retry reconciles it before composing Git context.
Reset/replan clear it only after their authorized Git reset succeeds; partial
breakdown preserves it along with the worktree.

`hashd reject <workstream> --reset` is an explicit recovery for a stopped
implementation whose pending attempt changed history. It restores that attempt's
recorded starting HEAD, discards the attempt's committed/staged/unstaged/untracked
changes, clears its saved agent session and checkpoint, and preserves the plan's
completed micro-commits and review guidance. Ordinary `reset` redos the whole
plan. Published history uses the existing PR rewrite rule and an explicit origin
lease, retained across retries. A running or unverifiable conflicting execution,
changed branch, unreadable publication state, or unfinished merge/rebase refuses
recovery without resetting files.

Before rewinding, checkpoint reset records `reset_discard` with every commit
reachable from the backup's saved original tip and not from checkpoint HEAD,
including merged history. Retained checkpoint history is never a dropped origin.
A record-write failure prevents the rewind. The discard is stamped only after
an observed rewind; a failed rewind withdraws it only if HEAD provably remains
at its original tip. Later failures preserve the backup, checkpoint and discard.
Retries use the saved original tip and reuse the same scoped discard, even at
checkpoint HEAD; an earlier unstamped record remains unresolved. Its receipt
transaction explicitly refuses until the required discard has observed rewind
confirmation; HEAD already equaling the checkpoint cannot supply that confirmation.
The original discard, completed intents, checkpoint and backup remain intact,
with no success receipt or receipt-backed cleanup. Once the
checkpoint receipt commits, cleanup performs no rewind or discard writes.

The unchanged checkpoint's receipt transaction also retires completed intents
for its pending micro-commit whose resolved SHAs are dropped origins of that
confirmed discard or reach them through earlier proven rewrite links, on the
same project, repository, workstream and branch. This includes a successful
rebase followed by failed publication; investigative evidence grants no link. Their outcome
becomes `did_not_survive`; SHA, trees, candidates, attribution, replacement links
and historical commit rows remain evidence. Retained and unrelated intents stay
unchanged. A changed checkpoint or failed transaction retires nothing, and
receipt events publish only after commit. Restarting a discarded, unpublished
FIX invokes fresh implementation, ordinary verification and commit completion
instead of adopting its old SHA or reporting its rewrite gap. Earlier completed
micro-commits, plan completion and review guidance remain. Cleanup-only retries
leave subsequent intents alone.

It is also available at `awaiting_human_review` with a pending checkpoint, to
discard a parked attempt while keeping the completed micro-commits. There it
closes the parked run (`run:{project}:{ws}`) first, as the full reset does, and
the receipt's transaction ends the park through the `reset` transition to
`active`, so a receipt that lands has always left the park. A park with no
pending checkpoint refuses with nothing touched, and any other running or
unverifiable execution still refuses. A refusal after the close says the run was
closed and the workstream is still parked: approve, reject and the same
`reject --reset` retry still work, with nothing left to close.

Before destruction, one private worktree-owned backup retains current history,
index and files (including ignored files); failure to preserve it refuses reset.
The backup survives an interrupted reset for retry and is removed after verified
reset and its durable audit receipt. A reset refused before it moves the worktree
leaves no backup behind. In the same transaction that deletes the
unchanged checkpoint and writes `checkpoint_reset`, the reset retires the
merge-gate repair at the story's recovery key, including a record owned by an
earlier workstream (or the workstream recovery key when unlinked). An existing
repair gets its own `merge_gate_repair_retired` timeline entry containing the
whole row, with operation `reject --reset`; absence adds no entry. Both
receipts publish only after commit. A changed checkpoint or receipt-write
failure leaves the checkpoint, repair and timeline untouched. The next gate
uses the repo's configured commands and a new failure has one automatic FIX.
A retry after the backup receipt only finishes cleanup, without retiring
another repair or writing another receipt. Before the receipt, a retry already
at checkpoint HEAD after an earlier attempt moved HEAD off the checkpoint
requires a clean worktree: pending or unreadable edits refuse reuse of the
earlier backup rather than discarding files it may not contain. When the earlier
attempt started at the checkpoint itself, the retry reuses its backup and
discards the pending edits, so re-running `hashd reject <story> --reset`
finishes an interrupted reset. Worktree deletion removes remaining
backup data; there is no permanent
checkpoint archive or cleanup timer. Reset does not restart implementation:
`hashd run` re-enters normal implementation, tests and review. The checkpoint
records HEAD, not a historical dirty-file snapshot; resetting explicitly discards
all pending edits, including any that existed before the failed invocation.

```mermaid
flowchart TD
    START["hashd run STORY-xxxx"] --> LOAD[Load: validate config]

    subgraph EACH["For Each Micro-Commit"]
        LOAD --> SELECT[Select: pick next undone commit]
        SELECT --> IMPL

        subgraph ITR["Implement/Test/Review (up to 5x)"]
            IMPL[Implement: agent writes code] --> TEST[Test: run tests]
            TEST -->|FAIL| IMPL
            TEST -->|PASS| REVIEW[Review: AI code review]
            REVIEW -->|REJECT| IMPL
            REVIEW -->|APPROVE| DONE[Commit approved]
        end

        DONE --> GATE{Human Review Gate}
    end

    GATE -->|"Supervised: hashd approve"| LOAD
    GATE -->|"Supervised: hashd reject"| IMPL
    GATE -->|"Gatekeeper: auto-approve\n(tests pass + AI approves)"| LOAD
    GATE -->|"Gatekeeper: auto-reject\n(request_changes, up to 5x)"| IMPL
    GATE -->|"5x exhausted"| HITL[Escalate to human]

    GATE -->|All commits done| NEXT[Phase 3: Final Branch Review]
```

**The park at the human review gate.** The park writes one explanation on
its `run_blocked` standing row, which no client rewords: the park's reason, which stands on its own
(supervised mode's names its rule -- it stops after every micro-commit
whatever the review's confidence; the gatekeeper and autonomous reasons
name the confidence and the threshold it fell short of); the micro-commit
the run stopped on, by id and title; the stage review's verdict and
confidence against the commit threshold, as separate facts, naming the
review by its id (`GET /reviews/{id}` serves the whole record); and the
steps for the decision -- approve commits that micro-commit and continues
with the next micro-commit, or with the final review when the stopped one
is the plan's last micro-commit, and reject re-implements with the
operator's guidance. When the cycle carried no review evidence the
explanation says no review was recorded for the micro-commit and states no verdict.

**Pre-commit hook in the test stage.** After the test stage auto-stages the implementer's work and runs the configured build command, it runs the repository's pre-commit hook on the staged change with `git hook run --ignore-missing pre-commit` in the worktree, then the configured test command. Git resolves the hook from the repository's own configuration. The hook runs whether or not a test command is configured or `tests_skipped` is set. A hook that exits non-zero ends the stage as a test failure: the implementer is retried with the hook's exit status and complete output as its test-failure feedback, under the same adjudication, loop guards and attempt budget, and the output is kept as `stages/pre-commit.log` in the run directory. When the installed git has no `git hook run` (older than 2.36), the stage records the skip in its log and goes on to the tests. One `test_timeout` deadline bounds the whole stage body -- the staging, the build, the hook with its git support probe, the tests and the required-verification recheck together -- and the phase that uses it up ends the stage with the stage's timeout report: a build or test kill parks for a human (below), and a staging or hook kill fails the run.

**Setup in the test stage.** When the repository has a `setup_cmd`, the test stage runs it immediately before each test command it actually executes -- after the staging, the build and the hook, and again before every later test command of the same stage: a fast check, the full command a carried fast check falls back to, an automatic FIX's required verification, a judge-requested re-run of the tests -- and before the committed-breakage probe's test command at HEAD. No success exempts a later test command from it, and nothing caches it. A test command answered by a reused verdict runs no setup, nor does a skipped or deferred test gate, a build, a lint stage or the hook. The verdict a test command records names the setup command it ran after, and only a verdict recorded after the same setup command, none for none, is reused. Each setup run has its own `test_timeout` (none when `test_timeout` sets no limit), and the stage's shared deadline stops while it runs, so setup spends none of the build's, hook's or tests' time and leaves the remaining work what it had. Its whole console is kept as one of the stage's executions. A setup that does not pass -- a non-zero exit, a `test_timeout` kill, a launch it did not get or a run it could not complete -- runs no test: there is no test verdict, test failure, judge, fix round or committed breakage, and the run fails at `test` under failure code `test.setup_failed`, its Diagnostic titled `Setup failed for repository <repo>` with the end of setup's output, its execution, and a `hashd project repo edit <repo>` step to correct or clear the command; the stage is not retried. The stage's activity limit and the housekeeping failsafe of its `test` stamp add `test_timeout` for each of the up to three setup runs a stage makes, and the committed-breakage probe's limit adds it once. Staging retries an `index.lock` collision as the commit stage does; staging that still fails fails the stage, so the hook never judges a stale index. The hook runs once per test-stage execution; an automatic FIX's required-verification recheck does not rerun it, and anything it changes in the worktree stays. The commit stage still runs the hook at commit.

**Setup in merge verification.** When the target repository has a `setup_cmd`, the merge gate and post-rebase verification -- the runner's gate and rebase leg, and the merge workflow's post-rebase verification alike -- run it immediately before each test command they actually execute: the gate's suite, a post-rebase fast check and the full command it falls back to, a required (repair) test verification, a judge-requested re-run of a test, and the red-base comparison's run of the failed test on the base checkout. The build, a regeneration build, the lint check and a build-only verification run no setup, by the role each run has even when its command is the same text as the test command, and their order is unchanged: lint still runs first, and a build still runs before the tests. A test command answered by a recorded pass runs no setup, and only a pass recorded after the same setup command, none for none, answers: the suite's own reuse, the pre-rebase proof and the full+fast pair, a pass carried by clean sync rebases, a base verdict and a landed commit's association all key on it, and the failed run's base comparison and re-run run after the setup command that run followed, whatever the configuration says by then, so a build-only post-rebase decision keeps a carried pass only when that pass was prepared the same way. Each setup run has its own `test_timeout` (none when `test_timeout` sets no limit); a fast decision's shared `test_timeout` stops its clock while setup runs, so setup spends none of the build's, fast check's or fallback's time. A setup that does not pass -- a non-zero exit, a `test_timeout` kill, a launch it did not get or a run it could not complete -- runs no test and stops the operation: there is no test verdict, red-base comparison, judge, repair or fast fallback, only the Diagnostic `Setup failed for repository <repo>` (source `setup.failed`, failure code `test.setup_failed`) with the end of setup's output and a `hashd project repo edit <repo>` step to correct or clear the command. On the runner its whole console is kept as one of the gate's executions, and the gate does not retry it.

**Time-bound park in the test stage.** When the project's own `test_timeout` stops the test stage's build or test command, no command has failed, so there is nothing to adjudicate, guard or probe. The run parks at the agent-stop landing under the time-bound report (`Test stage exceeded its time bound; no failing test was detected`): the leg, how long it ran against the bound, and the Go, compare, trim and raise steps. The stage note records it `blocked`, not `failed`. Go re-runs the same micro-commit and reject re-runs it with the `-f` guidance; nothing is committed for the stop, and an approve that finds no live run commits nothing either. Only hashd's own bound qualifies: a test command that exits non-zero on its runner's internal timeout (Go's `panic: test timed out`) is an ordinary failed command and goes through adjudication like any other. A kill of the staging or pre-commit hook step and a stage with no positive `test_timeout` keep the failed run.

**Build side effects in the test and commit stages.** The test stage stages the worktree, and the commit stage stages it again, through `mergeflow.StageWorktree`, which never stages a path the repo's `build_side_effects` names (`restore`, `clean`, `ignore`). After the build and the tests the stage restores each `restore` path the command changed from clean and removes each `clean` path it created; a path dirty before the command is left alone, and one `build_side_effects` timeline row says what was done. A `restore` path that holds an edit -- an agent's real lockfile change, say, read by the review stage in the checkout on the story's runner -- parks the human review gate with "build-owned path edited: <paths>" in every autonomy mode, autonomous included; `hashd approve` commits it with the change, and the commit stage refuses it without that approval. The implementation's dirty checks leave `ignore` paths out.

**Fast check in the test stage.** The test stage's configured test gate runs one of two checks. The full check is the effective impl-phase test command (`test_cmd`, falling through to `merge_gate_test_cmd`). The fast check is `fast_test_cmd`, handed the files the branch touched. Each repository row carries its own `fast_test_cmd` and `commit_check` (`hashd project repo edit <repo> --fast-test-cmd ... --commit-check fast|full`, or `--repo-fast-test-cmd` on a multi-repo `hashd project add`), and a workstream runs its target repo's (a one-repository project's, its one row's), whose worktree is the one the touched list is taken from. A repo's `commit_check` picks: `fast` runs `fast_test_cmd`, `full` runs the full check, and unset runs `fast_test_cmd` when one is set and the full check otherwise. The repo edit and project create paths refuse a combination the stage cannot run in a repo's values -- `commit_check` `fast` with no `fast_test_cmd`, or a value other than `fast` or `full` -- and the test stage, after the pre-commit hook, refuses it from a row changed by other means: the stage fails with that Diagnostic, is not retried, and runs no other command. The fast check runs `fast_test_cmd` with the stage's `tests_skipped` handling, deadline, failure parsing, loop guards, baseline exclusion and unresolvable-command skip. Baseline exclusion never passes a run whose build adapter reports that its failures cannot prove the whole build compiled unless the build command passed earlier in the same test-stage run; such a run stays test failed, and its baseline note and failure say why and name `build_cmd`. Its handoff is the list of every path that differs between the workstream's merge base (the same fork point the branch's other evidence uses) and the worktree's content -- the branch's commits, the staged change, the hook's rewrites and non-ignored untracked files -- taken with renames off, so a rename lists both its old and new path, and a deleted file is listed. The list is deduplicated, sorted and written one path per line, newline-terminated, to `stages/touched-files.txt` in the run directory; an empty set is an empty file. The command's environment carries `HASHD_TOUCHED_FILES` (that file's absolute path), `HASHD_TOUCHED_FILES_COUNT`, `HASHD_BASE_SHA` (the merge base), `HASHD_HEAD_SHA` (the worktree's HEAD) and `HASHD_TOUCHED_FILES_INLINE`, the complete list, only when it is at most 32 KiB; a longer list leaves that variable absent, never partial, and the file stays complete. A git failure taking the list fails the stage. When a touched path contains a newline, which the line-per-path list cannot carry, the stage runs the full check instead and records why. The plan's last undone micro-commit runs `merge_gate_test_cmd` as its full check until a passing test-stage run of it is recorded for that micro-commit on the branch head the stage runs on, and takes the fast check after that. A head that only the workstream's recorded clean sync rebases moved since that pass -- publish, story, pre-merge or merge-gate rebases that replayed every commit unchanged, never an AI-resolve, owned-conflict heal or regeneration rebase -- is released by the pass they carried: the stage runs the fast check handed both sides' paths, without the merge gate's post-rebase decision and whatever migrations either side added: the branch's against the current merge base and every path the base changed between the merge base the pass's tested commit sat on and the current one, the whole chain as one range, with each side's count on the touched-file record. Its `check_reason` names the micro-commit, the pass's tested commit and recording time, the head it was carried to and each side's path count. A later round on that head is carried again, since a fast check's evidence never counts as the full run, and a fast check standing in for that run is never handed the branch's paths alone. A passing fast check is accepted only once a `test_verdict_reused` row names the carried full pass, the fast check's pass the verdict store retained and the range the full pass was carried across -- its tested commit and the head. A list that cannot be taken or carried runs `merge_gate_test_cmd` on the head instead; a fast check that fails or cannot resolve its test target, or whose pass is not retained or whose row cannot be recorded, is followed by it on the same tree. Either way the command is executed rather than answered from a recorded pass, with the reason recorded, and that run is the head's own full pass. The record names the check. Every `test_result` row whose verdict a test command produced carries metadata `check` (`fast` or `full`), plus `touched_files` (the count) for a fast check and `check_reason` for a fast configuration's fallback; the row's content takes the same label after its qualifiers -- `COMMIT-X - Test PASSED (fast check, 12 touched files)`, `COMMIT-X - Test PASSED (baseline excluded; full check)` -- and `result` keeps its values. An automatic FIX's required verification produces the verdict it records, so that row reads `(required verification; full check)` whatever the configured gate ran first. A hook refusal's row names no check, since no test command ran. `stages/test.log` opens with a `=== CHECK ===` header naming the check, `touched_files` for a fast check, the fallback's `check_reason` and the command, ahead of `=== STDOUT ===` and of any baseline note; the reason and command are Go-quoted with `===` escaped, so no command can add a field or open a section, and a required verification's log reads `full`, as it runs the recorded command. The per-commit reviewer reads the row's metadata (the header when no row landed) and the final reviewer reads that header, and both say in their test results when the result came from a fast check and how many touched files it covered; a full check reads as it always has. When the run's tests were covered by the full+fast pair -- the last test record is a passing fast check for the plan's last micro-commit, and the header's recorded `check_reason` names the full pass that released it, with that pass's tested commit and recording time, written by the same one definition the test stage builds the reason with -- both reviewers' test results cite both records instead, each as recorded: the full suite's pass with its tested commit and recording time, and the fast check's pass on the final tree with its recording time and touched-file count, its time read from the fast check's own result row through the round's prefetched latest-transcript read for that micro-commit. A release carried across clean sync rebases is cited the same way, its `check_reason` read back by the same one definition the test stage writes it with, and the citation also names the clean rebase between the two passes -- the full pass's tested commit and the head it was carried to -- and how many touched paths the branch and the base's move under it each handed the fast check. A miss -- a reason neither reader knows -- keeps the fast-check sentence, and so does a fast check with no recording row to take the fast leg's time from. A fast pass never satisfies an automatic FIX's test-kind required verification: the recorded command always runs after it. The pre-push gate and the finalize gates always run the full suite; the merge gate runs its full suite before any rebase, and what verifies a rebased tree, on the gate's leg and every other path, is the post-rebase check (see Post-rebase check).

**Repository commands.** `lint_cmd` and `setup_cmd` belong to each repository row, the sole repository of a one-repository project included. `setup_cmd` is the repository's preparation command, independent of the project's `hooks.setup` workspace hook; empty runs no setup. A value a person gave or cleared stands: no proposal of the detect agent replaces it.

**Lint in the merge gate.** When the scope has a `lint_cmd`, the merge gate runs it before its full suite, and its auto-rebase leg runs it (the full command only) before the fast check or the full command, by the same run, after the leg's documentation commit: stamped `merge_gate_lint` and back to `merge_gate` after it, logged to `stages/merge_gate_lint.log` (`stages/rebase_verify_lint.log` after a rebase), with its own `test_timeout`, and a recorded pass of the lint command for exactly this content standing in. No pass of the test command stands in for it: lint's verdicts carry the configured lint command and the suite `lint`. A lint failure is the gate's failure, titled `Merge gate lint failed (exit N)` with the note that the tests did not run, and its repair re-runs the lint command; the suite does not run. A lint command that passes on its judge-requested re-run, or a lint failure that is accepted, settles lint alone: the suite (after a rebase, the post-rebase tests) then runs before the gate goes on. A lint check runs before every test the verification runs, a recorded repair's required test check included, and the test command's full+fast pair never stands in for it. The lint check runs with an empty baseline.

---

## Phase 3: Final Branch Review

```mermaid
flowchart TD
    TRIGGER["All micro-commits complete"] --> ROUND{"FIX since the last verdict?"}
    ROUND -->|"No: entry round, or a fallback"| FULLROUND["Full round:<br/>AI reviews entire branch diff"]
    ROUND -->|"Yes"| DELTAROUND["Delta round:<br/>AI checks the FIX commits answer<br/>the last verdict's findings"]
    FULLROUND --> AI{Verdict}
    DELTAROUND --> AI
    MG -->|"Post-rebase build fails"| ASSESS[Shared failure assessment]
    MGV -->|"Verification fails"| ASSESS
    ASSESS -->|"In-scope defect; allowance unused"| GENERATED["Generate one automatic FIX"]
    GENERATED --> IMPLEMENT["Existing implement/test/review loop"] --> TRIGGER
    MG -->|"Rebase conflict"| CONFLICT[merge_conflicts]
    ASSESS -->|"Unresolved"| VERIFY[merge_test_failed]
    ASSESS -->|"Agent-output stop: FIX failed, branch build break not FIXABLE, or still failing after the FIX"| STOPPARK["awaiting_human_review (agent stop)<br/>Go re-runs the gate"]
    STOPPARK -->|approve| TRIGGER
    MGV -->|"Suite, or post-rebase build or tests, stopped by hashd's own test_timeout"| TIMEPARK["awaiting_human_review (time-bound park)<br/>no comparison, ruling or FIX"]
    TIMEPARK -->|"approve: re-run the gate on the unchanged head"| TRIGGER
    TIMEPARK -->|"reject: append one operator FIX, allowance not claimed"| IMPLEMENT
    MGV -->|"Suite did not exit normally, other than test_timeout: the test command ended without a result hashd could read<br/>how it ended; not judged, no comparison or FIX"| BLOCKED
    ASSESS -->|"Judge-requested re-run did not exit normally: the same no-result report, not judged"| VERIFY
    ASSESS -->|"Adjudicator/base probe cannot complete"| FAILED
    MG -->|"Other failure"| BLOCKED["Run stops; diagnostic preserved"]
    AI -->|APPROVE| MG["Merge gate prepare: branch checks,<br/>rebase if needed, build after a rebase, gate commits"]
    MG -->|PREPARED| MGV["Merge gate verify: the full test,<br/>secret scan"]
    MGV -->|"PASS, approval still current"| READY[Ready to Merge]
    MGV -->|"PASS, a change made the approval stale"| TRIGGER
    AI -->|"ERROR / timeout exhaustion"| FAILED["Run failed; runner released\nMacro stage, code and PR preserved"]
    AI -->|CONCERNS| MODE{"Autonomous, a minor or major finding,<br/>under the round cap, and progress?"}
    MODE -->|"Yes"| AUTOFIX["Automatic round: append one FIX<br/>folding the review's findings"] --> TRIGGER
    MODE -->|"Autonomous, nit / suggestion only, under the round cap"| DISMISS["Record one ruling per finding<br/>and proceed as an approve"] --> MG
    MODE -->|"No, or gatekeeper / supervised"| HUMAN["final_review_with_concerns\nHuman decides"]
    HUMAN -->|"hashd merge: proceed\ndespite concerns"| MERGE["Merge flow; existing gates apply"]
    HUMAN -->|"hashd reject"| FIX["Append one authorized FIX\nExisting implement/test/review loop, up to 5x"] --> TRIGGER
```

**Order of the all-complete leg.** Final review runs before any merge-gate
work. The review is semantic and the rebase mechanical: when the reviewed code
does what it should and the one full test after the rebase passes, the rebase
did not break it. The order is pinned at workflow run start (version
`final-review-before-merge-gate`) and handed to its children and continued executions
(`WorkstreamRunInput.LaneOrder`). A rejected branch spends no rebase, build or
test, and nothing rebases the branch before the verdict. The leg runs, in order (`runAllCompleteLeg`):

1. The merge-ready reconcile (to `ready_to_merge`, or the PR state) and the
   externally-merged completion. A merge-gate repair completing stays
   `implementing` here (see **Repair readiness** below).
2. The hold boundary between the merge gate and final review, then final
   review. Reject, a concerns park or self-heal FIX, error and cancel take
   their exits and run no merge-gate work. A nit-only dismissal proceeds as
   an approve, through the gate and full test before ready to merge.
3. On approve, the hold boundary before the merge gate, then the gate's entry
   heal and its prepare phase: the entry admission, the fetch, the migration
   preparation, the gate's pre-test checks and, for a branch behind its base,
   the rebase and its post-rebase build, with every commit the gate makes (the
   migration renumber, the regeneration commit, the trailing-whitespace fix).
   It builds only after a rebase: a branch it does not rebase was built by its
   last commit's own test stage. It runs no test command.
4. The post-gate dirty check and its ownership heal.
5. The gate's verify phase on the prepared head: after any rebase the verify
   phase performs and before the full test, in `spec_mode repo` when the
   configured merge mode is PR, the verify phase writes the story's SPEC update
   -- omitted when `spec_repo` names another repository, whose SPEC the code PR
   cannot carry and the archive publishes separately after the merge -- and
   (when the requirements destination is the workstream's repository and base
   branch) REQS burn as one ordinary workstream commit (`merge_doc_update`) in the
   workstream checkout, holding no merge lock or cross-workstream lock. It writes nothing in
   any other spec mode or merge mode, in the prepare or legacy whole-gate
   phases, when `HEAD` is already a `merge_doc_update` commit (including a clean
   replay), or when nothing is staged; a REQS destination in another repository
   or branch is left untouched. Before any rebase hashd runs on a workstream, if the
   workstream's tip is a hashd `merge_doc_update` commit that would not apply cleanly
   once the workstream's other commits are replayed onto the rebase target, hashd drops that tip before rebasing the workstream's other
   commits; a docs tip that applies cleanly stays and is replayed, a docs commit
   buried under any later workstream commit is treated as ordinary history, and the
   docs are written again at the next merge gate (or inside the merge hold
   when the drop happened there). From then on the commit is an ordinary workstream
   commit covered by the full test, the PR and the merge gate's review link
   (with no test proof, forge check or approval exempted or inherited). Next run
   the one full merge-gate test (no fast check stands in, since no full pass of
   this tree exists), the after-suite checks, the FIX's required verification
   and the secret scan, with the gate's existing flake, granted re-run and
   verdict-reuse rules. A base that moved since the prepare phase is rebased and
   verified there. Its exits -- a failed build or test included, whose FIX runs
   the same order -- start from `ready_to_merge` or the PR state and end where
   they end from `active`.
6. The dirty check and heal again, then the final-review currency answer
   (`FinalReviewCurrencyOf`, the merge guards' own): the gate's own changes
   keep the approval current through their recorded links; any other change
   leaves it stale, and the run goes round to the next cycle without
   announcing.
7. When the reconcile found the PR open, the PR publish of exactly the
   revision the full test passed, through the publish and its guard;
   review bots see that tested tree. What to publish is read from the branch
   as the gate left it, so a gate rebase or commit is published, and a PR
   already carrying it is up to date. Before anything is pushed the push
   checks that the branch is still that revision and its base has not moved
   past it (`PRPushInput.TestedHead`); otherwise it pushes nothing and the run
   goes round to the next cycle, back through the gate's rebase, build and
   full test, publishing only what that pass tested.
8. When the run was dispatched with `workflow.qa_verification` (default
   false), the `qa_verification` step below.
9. A merge-gate repair's deferred readiness (below), then the run row marked
   passed and `run_complete` (`ready_to_merge`).

Merge and PR create from `ready_to_merge` stay refused while the gate runs
after the approval: the run's live claim and stamp fail `no_active_work`.
`runner_stage` reads `test` during the end-game commit's build, `final_review`
during the review, `merge_gate` while the gate runs and `qa_verification`
during that step.

**QA verification.** An optional step for QA's per-criterion evidence
report. The run takes `workflow.qa_verification` from the project config when
it is dispatched (`WorkstreamRunInput.QAVerification`) and carries it through
its continuations; a run dispatched without it, and every history recorded
before the field, schedules no step, so the off path runs no activity, agent
call, evidence read or prompt and asks for no approval. When on, every
approval that reaches step 8 -- an approving review, a nit-only dismissal, an
operator-approved continuation and a verified repair alike -- runs it: the
`qa_verification` stamp (an outer-leg stage, so the run reads `running` and
structural commands are refused), then the final-review whole stage in its QA
mode (`RunnerFinalReviewInput.QAVerification`, naming the approval, its
reviewer session and the revision the gate verified), on the workstream's
runner with the owner's credentials. It holds no merge lock or queue slot, and
it runs under final review's agent settings and `stages.final_review.timeout`
(the review floor applies; housekeeping reaps the stamp at the `final_review`
row), never the gate's test deadline. The reviewer resumes the approval's
session, or a fresh reviewer starts when that session is gone (a
`review_session_fallback` transcript row says why), with the same rendered
`qa_verification` prompt: the story's criteria by id and recorded text, the
verified revision, the branch inventories and the build and test evidence --
each planned commit's results and the merge gate's executions since the
approval -- and the story's delivery history across every run, read whole in
one snapshot (`review.LoadQAHistory`): its story and workstream Activity
(without `stage_changed`), intent versions (criterion, descope, plan,
micro-commit and requirement-input lineage), every review round with its
superseded or current standing, every intent capture with the versions,
rulings and tracker captures it was handed and the planning intent in force,
the latest applied planner output, the saved content of those tracker
captures (never refreshed from the tracker), every clarification whole (planning
rounds, the workstream's own and any an invocation was handed), human gate
decisions with their feedback and author, the chat actions executed on the
story (never the chat's messages, attachments or connector reads), each invocation's saved prompt (checked against its capture's
digest), the captures a split or Arc decision applied from another story, operator guidance with its
consumption, PR review threads, recorded commits, commit transformations with
each origin's disposition and origin-result links, and the parent Arc's scope, plus what the
records cannot say. Its JSON carries the review verdict and a `verification` report
naming the story, the approval, the verified revision, the assessed scope and
one entry per applicable criterion (its id and text, fulfillment, what the
reviewer inspected, evidence of kind `review_only`, `passed`, `failed`,
`skipped`, `accepted_baseline`, `reused` or `unavailable` -- a test result
names its test, a reused result or accepted baseline its source -- and the
human checks left, each with its reason), the `changes` that reconcile the
delivered diff with that history (each a criterion, commit, fix, rework,
reset, manual edit, conflict resolution, documentation or unlinked change,
delivered, omitted, replaced, unmatched or unavailable, citing the history
refs or decisions it rests on), the `decisions` it assessed (source, scope,
applicability -- `applies`, `superseded` with what superseded it,
`not_applicable` or `unmatched` -- and assessment; every guidance row and PR
thread among them), and, for an Arc's child, the Arc's scope beside the
child's contribution, the criteria and human checks staying the child's. The
step saves beside it a digest of the decisions it was given (directives,
acknowledged concerns, clarifications, executed chat actions, guidance and PR threads) and the
change hash it assessed, neither published, so a review read marks the report
stale once any of them changes or the branch's content, or what landed, is
not what it assessed. The
report is validated with the
output: an incomplete one is repaired in the same session up to the review's
output-repair budget, then fails. A missing automated check or an outstanding
human check is not a defect. An approve saves the report on the approved
review's `reviews.verification`; a criterion the branch does not meet is a
reject, persisted as a final review with concerns, its outcome row and the
report in one transaction,
and taken through the final-review concerns step as a review's concerns are:
an automatic FIX round, a park at `final_review_with_concerns`, or a nit-only
dismissal that proceeds. An error, a cancel or a failed write fails or
interrupts the run at `qa_verification` with the step's diagnostic, saves
nothing and leaves any earlier report as it was -- a failed history read and a
prompt over the reviewer's input limit included; the approval stays current
and merge stays offered, and `hashd run` is offered beside it
(`needs_final_review_or_merge_gate` passes after a run failed at
`qa_verification`) and runs the end game again. An operator-approved
continuation resumes the session the approved review recorded
(`reviews.data.session_id`). Every enabled cycle writes a fresh report, the
revision unchanged included: a saved report replaces the review's earlier
snapshot whole, so the latest complete snapshot is the one shown. It stays inside hashd: the review read serves it only to a reader of the project, with the step on, and marks it stale or current.

**QA evidence PR comment.** `workflow.qa_verification_pr_comment` (default
true, and only with `workflow.qa_verification` on) publishes a summary of the
saved report as a top-level **QA Evidence** comment on the workstream's PR,
rendered directly and deterministically from the report, which was scrubbed
before it was saved: the verified revision, the story's id and stored title,
the report's saved scope, for an Arc child the Arc's id and stored title with
the saved parent scope and the child's contribution, the applying decisions
and exceptions, every criterion by its recorded id and text with each piece of
evidence -- its kind (passed, failed, skipped, reused, unavailable, accepted
baseline or review only), named test, outcome as recorded, the inspection for
review-only evidence and a revision other than the assessed one -- and each
outstanding human check with its instruction and reason. It states that it
reports what was verified at that revision, not what merges or lands, and that
an Arc child's criteria do not verify the whole Arc. A changed report at the
same review and revision renders a new body, so it is new evidence.

It is published at two moments, by the same applicability the review reads
use to show a report as not stale: when a PR opens (after `hashd pr create`
publishes it) over a workstream already holding an applicable report, and when a successful
`qa_verification` cycle (an approve) has saved one for an existing PR -- after
the run released its runner stage and its row reads its end game, bound to the
review the step saved and the revision the gate verified, so neither the ready
notification nor an earlier cycle's report counts as this cycle's. A failed,
interrupted or concerns cycle, a stale report and either setting off publish
nothing. Each publication reads the PR's comments first: a PR already carrying
exactly that body is an ordinary repeat and gets nothing, an unreadable list
posts nothing, and an unanswered post is verified by reading before anything
is resent. Changed evidence at the same revision renders a new body, posted
beside earlier comments; no description or earlier comment is edited. Delivery
that falls short -- refused, unsupported, over the forge's size limit,
unconfirmed or unreadable -- records a `pr_qa_evidence` warning carrying the
comment's text, retired only once that same summary is confirmed on that PR,
never by another operation's success or another summary's confirmation. Both triggers publish as their own workflow's
last step, after it has given back its runner slot and execution claim, so
the merge and runner capacity never wait on it and a server restart retries
the attempt rather than losing it. It never changes the run's outcome, the PR's publication
or the merge, and takes no merge serialization.

**QA evidence tracker notes.** `workflow.qa_verification_tracker_comment`
(default false, and only with `workflow.qa_verification` on) sends the same
summary, whole, as a note to every tracker item linked to the story. Only a
successful `qa_verification` cycle sends it, at the same moment and bound to
the same review and revision as the PR comment; a PR opening sends none. It
goes whether or not the workstream has a PR, whatever
`workflow.qa_verification_pr_comment` says and however the PR comment fares.
A linked tracker item is a live attachment to one of the project's configured
trackers (the ones a story can be linked through, one whose connector still
declares a tracker -- a reference action, story creation or tracker events --
but can no longer write, or an item linked as a tracker item, whatever its
connector declares now); an unlinked item, an
attachment to any other connector, the project's Slack channel and connector
events get nothing. Each tracker's own `outbound_notes` still binds it: with
`enabled: false`, or an `events` list that selects nothing, it gets no QA
note; an omitted list or one naming any event lets it through. QA evidence is
not one of the `events` names, and selecting it is not needed. The notes speak
for the workstream's owner and go through the ordinary note delivery, account
and destination rules. Every item is delivered on its own: one that cannot
take a comment -- its connector no longer able to write included -- refuses it, finds it over its size limit or does not confirm
it is recorded on the story with its destination and reason, the others and
the PR comment are unaffected, and the run and the merge never change. A
preparation or recording failure the dispatch could not itself record on the
story is the publication activity's error, so its retry and, when it
persists, the unresolved-publication record speak, while the PR comment
still goes out. A
repeat of the same report is the same occurrence and is not sent twice; a
later cycle that saved different evidence is sent again. A queued delivery,
like a retry of an
outstanding QA note, re-reads its eligibility at send time and writes only
while its item is still a live linked
tracker item whose notes allow it, both settings are on and the note is the
summary of the workstream's current report; a retry also refuses while any
delivery of that report is still running. Otherwise nothing is written. No description,
link or item state is changed.

**Automatic FIX hand-off.** The gate's automatic FIX leaves the merge-ready
stage in the write that appends it: from `ready_to_merge`,
`final_review_with_concerns`, `pr_open` or `pr_approved`, the plan append, the
allowance binding and the move to `implementing` (`start_merge_gate_fix`, an
internal runner edge with no guards) land in one transaction, with their
`microcommit_added` and `state_changed` rows, published only after it commits
(`runflow.RecordAutomaticMergeGateFix`). The bind admission, taken with the
gate's own verification baseline, is the hand-off's admission. A failed write
appends, binds and moves nothing and announces nothing. Before that write the
server withdraws a forge_autocomplete auto-merge from a PR state, and a clear
that does not land refuses the append. From `active` or `implementing` the
stage is left to select's ordinary start of implementation. A FIX already bound
undone at a merge-ready or PR state whose append made no hand-off (one bound
before it existed) is handed off by select: the bound-FIX repair admission,
then `start_merge_gate_fix` to `implementing`, a PR state's auto-merge cleared
first. From such a state a plain `hashd run` is still refused while the final review is current (`dispatch.run.no_pipeline_forward`); a run dispatched by an offered clarification answer is let past that refusal while the FIX is bound undone, so select hands it off with the answer as its guidance. A refusal fails the run at select with the stage and FIX as they were. The run then
selects the FIX with the stage already `implementing`, so every read shows that stage, and merge and PR create are not offered from it. The
operator's `add_commit` (whose contract rows return `ready_to_merge` and
`merge_test_failed` to `active`) and `add_fix_commit` from merge-ready states
keep their `no_active_work` guard.

**Repair readiness.** A merge-gate repair is ready only once the repaired
branch is verified. When the plan completes with the workstream `implementing`
and the story's merge-gate record binding a FIX the plan marks done, the
merge-ready reconcile reads the forge as always (an open PR and whether it
carries the branch, a closed PR, an external merge) but makes none of its
readiness moves: no `all_commits_done` to `ready_to_merge` and no hop through
it to `pr_open` (`MergeReadyReconcileOutcome.ReadinessDeferred`). A PR merged
outside hashd still lands `merged`, straight from `implementing` by the
internal `github_merged`, its `state_changed` row in the same write. Final review then judges the repair at
`implementing`, and its concerns are decided as at `ready_to_merge`: the park
moves `implementing` -> `final_review_with_concerns` (`final_review_concerns`,
an internal runner edge) and opens the review gate, an autonomous FIX round
appends from `implementing` to `active` (the internal `add_fix_commit`, its
plan, move and `state_changed` row in one transaction, published after it
commits), and a nit-only dismissal proceeds as an approve. The park and the FIX round land only while the deciding run
still holds the workstream's runner claim, read in their own transaction, so
a delayed verdict never parks or appends over a replacement run. After the
approval, the gate's verify phase, the post-gate checks and the currency
answer, the run publishes the verified head to an open PR in either workstream
order (the gate-first publish before review carried a tip the verify phase
may have rebased or healed since), and then records readiness:
`implementing` -> `ready_to_merge`, or -> `pr_open` when the reconcile found
the PR open, by the internal `merge_gate_fix_verified`, with its
`state_changed` row in the same transaction, published after it commits, and
only while the run still holds the claim (`runflow.RecordRepairReadiness`,
version `repair-readiness-after-verify`).
Only then are the run row marked passed and `run_complete(ready_to_merge)`
announced. A refused record moves and announces nothing and fails the run at
`merge_gate` with the workstream `implementing`. A branch the approval no
longer describes, or a publish that rewrote it, goes round again at
`implementing`; a failed verification, a reject, a park, an error or a cancel
takes its own exit from `implementing` as it does from `active`, and never
passes through `ready_to_merge`. A retry after a failed or blocked
verification finds the repair done at `merge_test_failed` or `active`: select
returns it to `implementing` by `start_merge_gate_fix`, with its
`state_changed` row in the same write, so its readiness again waits for that
run's final review and verification.

**End-game commits.** With `workflow.final_commit_test=none`, the plan's final planned micro-commit and every FIX run
the implement / test / review loop as every micro-commit does, except that the
test stage runs the build (with its failure handling) and the pre-commit hook
and defers the test command: no `fast_test_cmd`, `test_cmd` or
`merge_gate_test_cmd` runs before final review (`TestStageInput.DeferTest`, a
`test_gate_deferred` SKIPPED row), and neither does an automatic FIX's
test-kind required verification, with `tests_skipped` set too: the merge
gate's required verification runs it after its full test. The cycle decides
this after select from the recorded selection and the workstream's order, for every
test-stage run of that cycle, its rebuilds after a per-commit reject included. The QA gate refuses only on a recorded red test,
so a deferred test does not block the commit.

The project setting `workflow.final_commit_test` selects `none` (defer),
`fast` (the usual touched-file check, irrespective of `gates.commit_check`), or
`full` (the merge gate's command, whose same-tree pass the gate reuses); unset, it is `fast` when the scope has a
`fast_test_cmd` and `full` otherwise, as an unset `gates.commit_check` is. It is
read once when the test stage starts; changes apply to the next stage. Earlier
commits keep `gates.commit_check`, and final review, gate and push keep their
order.

**What each review has.** With `none`, the per-commit review of an end-game commit reads
its build result and that no test of this commit has run yet: the full test
runs at the merge gate after final review. Final review reads, from the
records alone, each planned commit's own latest build and test results (the
final micro-commit's and the FIXes' test deferred, each build as its own build
result records it), the merge gate's
executions of its previous round (none in the first round), and that the gate
runs after its verdict (`GateAfterReview`). A failed full test reaches the
FIX, and the next final review sees it.

The order is selected at workflow-run start and kept by its children and
continued executions.

A current final-review failure remains visible at `ready_to_merge` and PR
stages; older implementation failures still retire when the stage advances.
At `merged` every run row retires, whatever its status or failed stage: no
final review or publish runs after the branch lands, so each run row there
(such as a merge refused at the post-rebase test gate) predates the landing.
An [unfinished archive](#unfinished-archive) still reads `failed`; that is the
landed merge's own record, not a run row.

An operator's `reject` appends one FIX and resumes implementation through
`reject: final_review_with_concerns -> active`. The existing
`workflow.max_review_attempts` budget applies: up to five implement/test/review
attempts on that same FIX, then the normal human gate on exhaustion. Once the
FIX commits, a final-review round runs, and the merge gate after its approval.

In gatekeeper and supervised modes every concerns verdict at `ready_to_merge`
parks at `final_review_with_concerns` for that decision. In autonomous mode the
run first considers an **automatic round** (`runflow.HandleFinalReviewConcerns`),
deciding in this order:

- `workflow.max_final_review_selfheal` is 0: park, reason "automatic FIX rounds
  disabled".
- The latest final review row is not the one this attempt persisted: park,
  reason "recorded no review of its own". An attempt that reported concerns
  without persisting a review (a git context or fetch failure) never acts on an
  earlier review's findings, blocking or not.
- The latest final review has no findings: park, reason "no findings".
- No finding is minor or major, and a finding's severity is none of major,
  minor, nit and suggestion: park, the findings named in the park reason. A
  review recording no finding severities parks too.
- The workstream's automatic rounds already number the cap: park, reason "cap
  reached", naming the count and the cap. This stops nit-only verdicts too.
- Every finding is a nit or suggestion: the run **dismisses them as nit-only**
  (below) and proceeds as an approve, with no FIX. Only an autonomous run (by
  config or the run's override, `runflow.FinalReviewNitOnlyConcerns`) has its
  final review treat nits and suggestions as a CONCERNS verdict: its prompt
  asks for a reject on any finding, and an approve that carries one is
  recorded as that reject, so a disabled or reached cap parks it as above. Every other final review, and every per-commit review,
  approves on nits and suggestions alone, and its reject still needs a major or
  minor finding.
- The verdict immediately follows an automatic round -- the newest round record
  is newer than the newest operator reject's plan change (post-completion,
  PR-state, or merge-gate stop; a merge-gate reject whose FIX was taken back is
  not one) -- and its minor-or-worse finding texts, trimmed and compared as a
  set, are the ones that round folded: park, reason "no progress". Reworded
  findings are progress. Every append records its plan change in the FIX's own
  transaction, so an operator FIX never lands without the reject marker this
  check reads.
- Otherwise the run appends one FIX through the same append as the operator's
  post-completion reject, with its default findings selection (the latest
  internal final review's findings, no guidance), moves the workstream from
  `ready_to_merge` to `active` and continues into the implement loop under the
  same `workflow.max_review_attempts` budget; the next final review judges it.

Each round is recorded in the FIX's own transaction as a `final_review_selfheal`
timeline row (round number, cap, run and the minor-or-worse texts it folded) and
a `loop_triggered` row with trigger `final_review_selfheal` and attempt
round/cap, so a FIX never lands without its count. The cap counts those rows for
the workstream, across restarts and new runs; an operator reject writes none, so
it neither counts nor resets the count. The FIX's `microcommit_added` row names
the `system` actor and the run, and its `plan_changed` reason is
`final_review_selfheal`. A retry of the step after the FIX committed continues
on that FIX. Each autonomous park records a `final_review_selfheal_parked`
timeline row naming why no round was taken (`park_reason` disabled, stale_review,
no_findings, no_severities, unrecognized_severity, cap_reached or no_progress)
and every finding the reason names, in full, in the park's own transaction with
the transition and its `state_changed` row: a failed record
rolls the park back and fails the step, whose retry decides again. The
`state_changed` frame carries a short form of the same reason.

A nit-only dismissal records one ruling per finding in
`workstreams.acknowledged_concerns`, through the same single writer and dedupe as
the operator's rulings, in one transaction: the finding's full text and class, the
final review row and the finding's position, source `auto_dismiss`, author `hashd`
with no user id in both modes, and a reason stating the dismissal was automatic and
nit-only. Each new ruling writes a `ruling_recorded` timeline row with actor
`system` naming the finding. The same transaction writes one
`final_review_nits_dismissed` timeline row per dismissed review (actor `system`),
naming the review and every finding with the ruling that covers it, new or
standing, so a later review re-raising nits already dismissed is recorded too; a
retry for the same review writes nothing. The transaction first rechecks that the
workstream is still at `ready_to_merge` with the same plan and that the review is
still the latest: an operator act that landed first (a reject's FIX) wins, nothing
is recorded and the run ends without the approve. The workstream stays at
`ready_to_merge` and the run completes as on an approve. The final review row keeps
its CONCERNS verdict and findings; runtime status reads a review its
`final_review_nits_dismissed` row names as approved
(`runflow.EffectiveReviewDecision`), so no read reports it as changes required. A
dismissal is not a round: it writes no `final_review_selfheal` row and does not
count toward the cap, though a cap that is 0 or reached parks first. Later final
reviews receive
these rulings like an operator's. PR-state
concerns (`pr_open`, `pr_approved`) never take a round in any mode. Existing
plans, reviews, and events are preserved; recorded workflow continuations remain
replayable.

The first final review of a branch is a **full entry round** over the whole
branch. The round after a FIX is a **delta round**. Its anchor is the newest
final-review row with a verdict (error rows are skipped) and the head that row
reviewed. It reviews only the commits the branch gained since that head: its
own commits that are not patch-equivalent to one the anchor carried, so base
commits a rebase brought in and faithful replays drop out, and a replay the
rebase changed stays in. The reviewer gets those commits' diff, every touched
file's content at head, the anchor's findings labelled A1..An, each FIX's plan
block, the operator's guidance and the acknowledged concerns. It answers two
questions -- is each labelled finding answered, and is the touched code
correct -- and reports nothing in files the delta does not touch. The round
falls back to full when there is no verdict yet; the newest verdict is a legacy
row that recorded no head; its head commit no longer exists; the branch has an
unreviewed merge commit since the verdict; no commit gained since the verdict
is a FIX; a reset or replan superseded the reviews, leaving no
verdict; the delta comes out empty; or `workflow.final_review_incremental_after_fix`
is false (default true, read every round).

When the newest verdict is an approval and every commit gained since its head
is a replay of a commit it reviewed -- a rebase whose conflicts were resolved
outside the merge, so no new commit of any kind -- the round is a **rebase
round** instead of a full one. It shows the reviewer git's comparison of the
approved commits with their replays, `git range-diff --creation-factor=100
<old fork point>..<approved head> <merge base>..<head>` (the old fork point is
the merge base of the approved head and the current one), the replays' recorded
messages and, at head, every file whose patch the comparison shows changed. It
asks one question: does each replayed commit still do what the approved commit
did, on the base as it is now. A finding must cite one of those files or a
replayed commit's full SHA, and verification sends any other back to the
reviewer; the prompt asks that it be about a line the comparison shows as
changed. A comparison that changes no file's patch makes the round full
(`empty_delta`). A rename's header names both of its paths, and a hunk header's function
context (`@@ path: func ...`) is not part of the path: each header is resolved
against the paths the replays touch. A comparison that names a
changed path the replays do not list, or that leaves a replay unpaired with its
approved commit, makes the round full too (`unmatched_path`): no changed file is
left out of the reviewer's scope unseen. Its verdict is handled like any final review's, and a FIX's
delta round then anchors on it. Its prompt is `final_review_rebase.md`.

Every row records `reviewed_head` and
`round_kind` (`full`, `delta` or `rebase`); a delta or rebase row, error rows
included, also records `anchor_head`. A
delta round measured against its reviewer's input limit also records, error rows
included, `prompt_mode` (`embedded` or `listed`), `prompt_chars` and
`prompt_limit_chars`; a full round and an unmeasured delta round record none of
them.
A reviewer agent may declare a prompt input limit (`prompt_input_limit_chars`
in its `agents` entry). A delta prompt over that limit, less a margin held back
for what the agent's harness wraps around it, withholds the touched files'
contents and lists each touched path instead, for the reviewer to read from the
worktree. A listed prompt still over it fails the round without invoking the
agent: the error row names the limit, the measured size and every prompt
section's size, and the round parks for a human decision.

The merge gate checks whether the assembled branch is ready for review and
integration; per-commit approval cannot establish compatibility with a moving
base branch. It runs the configured full-suite command (unless explicitly
skipped), refreshes the base, handles rebase and conflict checks, and scans for
secrets. It neither merges nor opens a PR.

When the project's own `test_timeout` stops the gate's full suite before the
rebase, or the post-rebase build or tests after it, no test has failed, so
there is nothing to compare on base, adjudicate or repair. The run parks at
the time-bound park, an agent-stop park whose reason is the time-bound report:
the leg, how long it ran against the bound, and the approve, compare, trim and
raise steps. The gate records its `merge_gate_result` row -- `TIMEOUT` for the
suite, the `FAILED` `rebase_blocked` row for a post-rebase kill, with the
failed fast check beside it when one sent verification to the full command --
and announces nothing of its own; the park is the one announcement. Approve
re-runs the gate on the unchanged head; reject appends one operator FIX
carrying the `-f` guidance, which does not claim the automatic FIX allowance. Only hashd's own bound qualifies: a suite that exits
non-zero on its runner's own timeout (Go's `panic: test timed out`) is an
ordinary failed command and goes through the failure assessment like any
other, and a gate with no positive `test_timeout`, where an enclosing deadline
fired instead, keeps its blocked exit back to `active`.

The rebase leg fails in two ways that need different operator actions, and the
`merge_gate_result` row's `failure_type` names which:

| `failure_type` | What happened | Where the workstream parks | Operator action |
|---|---|---|---|
| `rebase` | The rebase stopped ON conflicted files | `merge_conflicts` | AI resolve, or resolve by hand and retry the merge |
| `rebase_blocked` | The rebase was refused before it reached any file: unstaged changes, an unresolvable base ref, or a failed fetch **inside the rebase leg** | `active` | run |

A post-rebase build or test that hashd's own `test_timeout` stopped also
records `rebase_blocked`, but parks at the time-bound park above rather than
`active`, wherever that park is reachable.

The gate's own preliminary fetch is a different failure: it never reaches the
rebase leg, and its row carries `fetch_failure`. Only the rebase leg's fetch
lands under `rebase_blocked`.

Nothing needs resolving in the blocked case, so the server does not offer
`start_resolve` there, and the run that actually clears it is what the surfaces
show.

The `failure_type` is a diagnostic about a run that has ended, and it does not
decide what the operator is offered now. A surface enters the conflict recovery
on current authority only: the server's `start_resolve` action row, or the
workstream standing at `merge_conflicts`.

Temporal's 20-cycle ContinueAsNew boundary limits history size, not total
work; it is not a repair allowance.

### Merge-Gate Recovery Decision

Refused go-anyway presents the gate's recorded reasons for each considered route and the complete relevant test-name lists, labelled with their origins and naming kinds. If a historical failure has no recorded reasons, both refusal surfaces say so and name `hashd run <ws>` with the affected workstream substituted to rerun the merge gate and record fresh reasons.

Go-anyway compares only names of the same kind: adapter names with adapter-named baseline failures, and model names with model-named baseline failures. The adapter route retains exact-name membership matching; the model route requires equality of the complete name sets and retains its quoted, counted, build-proven and side-effect checks. When go-anyway is withheld, every applicable reason for each considered route is stored on the failure record, with complete name lists and their kinds where relevant. A model-named proper subset is refused because complete-set equality is required, not because it introduces a new failing test.

This policy changes recovery, not the integration checks. Failures occur before merge:
in the suite, post-rebase verification or required checks. The suite, post-rebase
tests and required test checks collect build adapter facts before side-effect
cleanup and carry them, the exit code and the side-effect policy outcome into
shared recovery. Required checks always execute as project commands without
test verdict lookup or recording.
The runner parks test failures identified as also failing on base when go-anyway
is unavailable. The baseline evaluation supplies that attribution, or
the judge carries it explicitly as `fails_on_base`; diagnosis wording is never
matched. The outcome is `verify_failed`, landing at `merge_test_failed` even
when agent-stop landing is enabled, with no new question or automatic FIX.
Its durable blocked record carries the shared `merge_gate.base_red` Diagnostic:
every recorded go-anyway refusal in plain words, its complete evidence, and any
inconclusive fresh-worktree comparison. The model's attribution is labelled
"named by model". Help offers inspection, a run after correcting the causes,
an add-commit repair with no recovery question pending, and closing the story;
it offers neither answering a nonexistent question nor another unchanged
AI decision. Availability remains controlled by the action guards.
Concrete REGRESSION and OBSOLETE repairs, environment handling, judge-requested
reruns, and acceptance of eligible baseline-only failures keep their rules.
A test-kind base run whose recorded test count is zero leaves the base comparison
unproven: it is inconclusive, records no pass-on-base finding and starts no
automatic re-run for new failures; a base pass with no recorded count keeps its
verdict and is stated as having no recorded test count.

This policy changes recovery, not the integration checks. Both failures occur before merge:
one before rebasing, the other during post-rebase verification.

**Rationale:** failure before or after rebase does not predict repairability.
Retry execution when a transient condition can clear; authorize code changes
only for an evidenced, in-scope defect. Repeating exhausted work unchanged or
generating more FIX commits is not evidence of progress.

```mermaid
flowchart TD
    PRE[Initial gate failure] --> BASE{"Same-kind baseline match?<br/>(adapter membership or model complete-set equality)"}
    POST[Post-rebase verification failure] --> BASE
    REQUIRED[Required test-check failure] --> BASE
    BASE -->|"Yes, accepted for this revision"| PASSED["Test phase passes on the accepted failures (stated)"]
    BASE -->|"Yes, not accepted"| OFFER["merge_test_failed, no judge, FIX or question;<br/>run_anyway row offers go-anyway"]
    OFFER -->|"hashd run --run-anyway: records tests, revision, who, when"| PRE
    BASE -->|No| ASSESS[Shared failure assessment]
    RESOLVE["AI resolve: established verification failure at resolving"] --> ASSESS
    ASSESS -->|Known transient infrastructure fault| RETRY[Existing bounded infrastructure retry]
    ASSESS -->|Actionable story defect| BUDGET{Automatic FIX allowance unused?}
    ASSESS -->|Needs environment correction or human ruling| STOP[Stop with evidence and corrective actions]
    ASSESS -->|"Also fails on base; go-anyway unavailable"| BASERED["merge_test_failed with shared Diagnostic;<br/>no new question, generation or allowance use"]
    ASSESS -->|"AI resolve: CANT_TELL needing repair guidance"| QUESTION["merge_test_failed (resolve_test_failed) with one blocking recovery clarification; allowance unused; add-commit and run refused until it is answered"]
    RESOLVE -->|"Same-failure question already pending: no adjudication"| QUESTION
    QUESTION -->|Same failure resolved again: no adjudication| QUESTION
    QUESTION -->|"Failure overtaken: command passes, another failure recorded, FIX bound, allowance claimed, reset, or close"| SUPERSEDED[Clarification superseded]
    QUESTION -->|"Answered: recovery-answer workflow, no re-adjudication"| ANSWERED["Append one FIX with the answer saved and the allowance consumed; merge_test_failed to active (add_fix_commit), one ordinary run"]
    ANSWERED --> LOOP
    BUDGET -->|No| HUMAN["merge_test_failed: operator decides<br/>(runner at implementing/active: agent-stop park)"]
    BUDGET -->|Yes| FIX[Persist allowance use; append one FIX]
    FIX -->|Runner| LOOP[Existing implement/test/review loop; default 5 attempts]
    FIX -->|AI resolve| HANDOFF["resolving to implementing (resolve_resume_run), one ordinary run"]
    HANDOFF --> LOOP
    LOOP -->|Approved and committed| GATE[Recheck merge gate]
    LOOP -->|Attempts exhausted| EXISTING[Existing human review gate]
    GATE -->|Pass| FINAL[Final branch review]
    GATE -->|Failure| ASSESS
```

- Preserve the failed command, tested revision and output. Where practical,
  compare the same check against the base in an isolated worktree. A passing
  base and failing story provide evidence of a regression; a failing base does
  not establish the same defect: the probe does not run setup hooks or inherit
  installed dependencies. Inconclusive evidence goes through existing
  adjudication, then to a human if cause or permissible scope remains unclear.
  The adjudicator receives the preserved failure capture
  (`stages/merge_gate_failure.log`) whole, in the runner and in AI resolve; a
  capture it cannot take fails adjudication with no repair authorized, never a
  ruling on a cut copy.
- Allow **one automatically generated FIX per story**, shared by both gate
  locations and AI resolve. Persist its consumption; restart, Go and another rebase do not
  replenish it. Further FIX work requires explicit operator authorization: the
  answer to a pending recovery clarification, or `hashd story add-commit`,
  which the server refuses while one is pending. A `merge_test_failed` park that
  schedules no FIX -- the runner's or AI resolve's -- names one list: `hashd
  answer`, `hashd show` and `hashd merge` while a recovery question is pending,
  otherwise `hashd show`, add-commit, `hashd run` and `hashd merge`; then AI
  resolve while the allowance is unspent, since a resolve can still adjudicate
  and schedule the FIX or open the question, or `hashd close` once it is spent;
  one that parks on the adjudicator's ruling also lists the failing tests the
  gate's output names beside the adjudicator's reason.
  `merge_gate_repairs` records the failed check before adjudication, including
  human-recovery exits. In the runner, a separate claim spends the allowance before generation
  and the command is atomically bound to the appended FIX. The claim and the bind each first
  admit the worktree against the record's current failure: on the workstream's branch, at the
  tested revision or a descendant still containing its base, with no operation in progress, no
  unmerged path, and no working change at a path already changed when the gate's verification
  began. A refused claim parks with nothing claimed; a refused bind binds nothing and leaves the allowance spent;
  neither touches the tree. An interrupted or invalid generation
  leaves the allowance spent, requiring an operator; it cannot silently repeat.
  An empty FIX list answering an OBSOLETE ruling on a test failure is no
  exception: it is an ordinary failed generation, so the claim stays consumed,
  the row is `FAILED`, and the gate stops or parks as for any generation that
  did not produce one valid FIX. The BUG-0275 automatic flake rerun that once
  followed it is retired; `merge_gate_flake_rerun` timeline rows already
  recorded still render.
  Later failures update separate current-failure evidence; recovery and merge
  verify that check as well as the original FIX's check, without renewing the allowance.
- **The judge-requested re-run is the runner merge gate's only automatic
  re-run.** It applies to the three verifications that reach the runner's
  recovery: the full suite, the post-rebase verification (build or tests) and
  the required checks (`verifyRequiredMergeGateCommand`). The merge gate is one
  gate stage, `merge_gate`, with one re-run allowance per workstream and branch
  head (the tested revision), a `gate_reruns` row shared by all three: a re-run
  spent by one of them is spent for the others at that head. Only a different
  head renews it -- never a server restart, a workflow replay, a retried gate
  activity, a later gate cycle in the same run, a later run, a resolve or a
  merge attempt. The judge's first call renders the retry form
  (`retry_offered`) only while that allowance is unspent; the offer reads the
  durable row, never the failing output. A retry request is checked with the
  implement loop's verbatim-quote check against the verification's captured
  output (Test-Conflict Escalation, "The verbatim-quote check"), less the
  framing hashd writes ahead of it -- the command, tested revision and base
  comparison -- so a quote must come from what the verification printed: the
  capture whole, its omitted middle included when the judge was shown an
  excerpt and told to search the evidence file; for structured evidence, the
  console pieces it was shown; a retry field on any
  verdict but CANT_TELL is ignored and that verdict routes as itself. A refused
  request is a final CANT_TELL: the park for a human ruling (`Merge-gate repair
  requires a human ruling: ...`), its reason naming the refusal. An honored
  request first checks that the checkout is still the tested revision and
  content, as the repair admission and the verdict store's content identity
  read it; one that is not claims and re-runs nothing and parks the same way,
  its reason saying the re-run did not run and why. Otherwise it claims the
  allowance with a key unique to that judge call, the claim and its
  `gate_rerun_started` timeline row in one write; a claim that fails or is
  denied re-runs nothing and parks as `The judge-requested re-run of the merge
  gate could not be recorded`. A granted claim stamps `merge_gate_rerun` and
  runs the failed command once, as the failing leg ran it, in the worktree at
  the tested revision with the profile's `test_timeout`: a suite or post-rebase
  test through the test verdict store without reuse, so its verdict replaces the
  failed one, a post-rebase build as that leg's build, which commits what a
  passing build regenerates, and a required check as a project command under
  the same site (builds are never cached). Nothing -- fetch, rebase,
  normalisation, FIX, agent call or edit -- runs between the ruling and the
  re-run, and `merge_gate` is stamped again once it returns. Its whole output
  is appended to the leg's stage log after the failed run's, which is never
  read back or rewritten (`stages/merge_gate_test.log`,
  `stages/rebase_verify_test.log`, `stages/merge_gate_required.log`, where a
  later required check of the same gate appends too, or
  `stages/merge_gate_rerun.log` for the post-rebase build, which writes none),
  and kept whole as its own `test_output` record; its result is a
  `gate_rerun_result` timeline row (`PASSED`, `FAILED` or `TIMED_OUT`) linking
  that record. A re-run whose log, output record or result row cannot be
  written, or a post-rebase build re-run stopped before its command ran (the
  worktree could not be read), fails the gate rather than going on without a
  result; nothing is recorded as passed for it. A pass continues the
  leg as that verification's pass would have: the checks after the suite, the
  post-rebase leg's route after its tests (over a head a rebuild of the gate's
  commit left, the gate's checks run again first), the post-rebase
  verification's next step after a build, without building again (a rebuild
  of the gate's commit is recorded and blocks when it undoes the gate's
  checks; the tests take what the re-run left of the deadline a first-time
  build shares with them; a regeneration commit that failed is the leg's
  blocked exit), or the next required check, then the secret scan and Ready. A timeout is that verification's own timeout: the
  suite's timeout leg, the post-rebase time-bound park or blocked exit, or the
  required check's timeout error. A failure is recorded whole as a FAILED
  `merge_gate_result` row and the record's current failure, and the judge rules
  once more on the re-run's output, beside the original base comparison, with
  no offer: REGRESSION, OBSOLETE or FIXABLE takes the story's one automatic FIX
  as usual, and CANT_TELL or any other verdict parks. A judge call that fails
  parks or errors as it always has. Resolve's verification recovery offers no
  re-run: there CANT_TELL stays final.
- **AI resolve is the second caller.** An established verification failure on a
  resolved tree -- before publishing, on the semantic leg, or when a rejected
  push's re-run verification fails -- is recovered while the workstream is
  still at `resolving`, in a recovery activity of its own. A FIX already bound and still undone is handed off to
  as it is; a recovery clarification already pending for the same failure
  (command and tested revision) stays pending and parks without adjudicating; a
  spent allowance, or a story with no problem or acceptance criteria, parks
  without adjudicating; otherwise the base comparison and the adjudicator
  rule. Beside REGRESSION and build FIXABLE (the code is wrong: an
  implementation correction), a test failure judged OBSOLETE (the tests are
  wrong) schedules a test correction. Generation receives the ruling whole,
  and the allowance is consumed in the same write that appends the FIX and
  binds its required verification and ruling, so an adjudication, generation,
  decline or refused append that stops consumes nothing. The FIX moves the
  workstream `resolving -> implementing` (`resolve_resume_run`) and one ordinary
  run takes it from the resolved tree through tests, review, commit, this gate
  and final review. When a non-repair test ruling explicitly attributes the
  failure to base (`fails_on_base`), resolve uses the same shared base-red
  Diagnostic at `merge_test_failed` (`resolve_test_failed`), rendering the
  recorded go-anyway refusals without opening a clarification, generating a
  FIX or consuming the allowance. Its `ai_resolve` standing record retains
  the established verification and any preservation instructions. Generic
  park help adds no answer or unchanged AI-resolve advice to this stop.
  Bound-FIX replay and an existing same-failure pending question keep their
  earlier routes. Other CANT_TELL rulings, in every autonomy mode, park at
  `merge_test_failed` (`resolve_test_failed`) and open one blocking,
  workstream-scoped recovery clarification (`merge_gate_recovery`) consuming
  no allowance. An adjudicator or base comparison that cannot complete, or an
  adjudicator that offers no verdict (never read as CANT_TELL), opens no
  question; it and a failed generation or append
  park there with the step's own failure on the record. The human's answer to
  that clarification is the ruling: it goes straight to FIX generation, and the
  one FIX it schedules consumes the same allowance (see [Answering a merge-gate
  recovery clarification](#answering-a-merge-gate-recovery-clarification)).
- **OBSOLETE means an outdated test only**, at the merge gate as in the
  implement loop: the merge gate's judge renders the same `prompts/adjudicate.md`
  and its FIX path the same repair-ruling section, so neither the judge nor a
  FIX acting on its ruling performs an environment repair. A flaky or
  environment failure is CANT_TELL, and at the merge gate it reaches the
  CANT_TELL park and repair-directed recovery clarification, unless
  the base-red stop above applies. An environment repair
  is carried out only when a human's answer to that clarification directs it.
- Reuse the normal FIX loop, resume/fallback machinery and attempt budget:
  five total attempts by default, not five additional retries. The failed gate
  command must be required verification within that loop and at the gate;
  explicit recovery and merge retain it too. Passing narrower
  checks or skipping configured tests cannot bypass it.
- Authentication, missing configuration/tooling and exhausted timeouts require
  corrective action, not speculative code generation. Infrastructure retries
  spend their budget, not the FIX allowance. Textual merge conflicts
  retain the conflict-resolution path.
- A gate failure whose every failing test the workstream's baseline recorded
  as failing before the story (named from the repo's build adapter facts
  about the run, a fresh and complete report, never parsed from console
  output; when no adapter fact and no console parse names a failure, the
  `failing_tests` agent stage names them, labelled "named by model", and
  offers go-anyway only when every name it returned is in the output
  verbatim, the runner's summary line it quoted is a line of the output that
  states, as a whole number, how many tests it named, its names are exactly
  the baseline's failing tests, and a build of the same content passed; a
  reader that names none is "could not read the failures" and nothing is
  offered; facts that cannot prove every
  part of the build compiled need a build that passed on the same content,
  the post-rebase verification's or one the gate runs for an otherwise
  eligible failure; never for a build failure) is not this story's to repair: it parks at `merge_test_failed` with no
  judge, FIX or recovery question, and the `run_anyway` availability row
  offers go-anyway. The park report and the row's note carry what the adapter cannot vouch for: its
  report names only these tests, so the command's exit status and the end of
  its raw output are shown, never parsed, for the operator to judge any other
  failure (another step of the command, lint, a build). Going anyway records `workstreams.merge_gate_acceptance` (tests, tested revision, who,
  when) with a `merge_gate_failures_accepted` timeline row; the next gate,
  full suite, post-rebase verification or required test check, passes on exactly those failures at
  that revision and states it, and the PR states them (its body at creation,
  a comment on a PR opened earlier). Anything else blocks and asks again.
- After the automatic allowance is spent, unresolved code failures park at
  `merge_test_failed` with evidence and valid operator actions -- except the
  run's own gate at `implementing` or `active` when the allowance is bound to
  a FIX or the runner's claim recorded a failed FIX generation, which parks at
  the agent-stop gate (see [Agent-stop landing](#agent-stop-landing-a-stop-that-is-not-a-question)).
  A claim with no recorded generation result keeps `merge_test_failed`.
  No automatic second FIX; a new run does not replenish that allowance.
- A post-rebase verification failure is checked on the integrated branch, and
  the branch stays there on both rebase paths: the direct rebase, and a
  regeneration-assisted rebase whose replay finished and whose tip
  regeneration recreated every taken path with a passing build. Recovery
  records the failure against that HEAD and goes through the assessment above.

### Retry Boundaries

Counts below are total attempts, including the first, not additional retries.

| Loop | Work retained | Budget / exit |
|---|---|---|
| Implement/test/review, including FIX | Same micro-commit and worktree; resume implementation when possible | `workflow.max_review_attempts`, default 5; approval commits, exhaustion reaches the human gate; terminal outcomes can stop earlier |
| Planner and story edit | Same proposal; validation feedback resumes the rejected attempt's session; infrastructure reruns resume the killed run's own registered session ID | Shared `runPlannerLoop`, up to 3 attempts |
| Review output repair, normal and final | Same review task and latest session; repair verdicts, not code | Shared budget of 3 calls across schema and verifier repairs. A lost/stale prior-round session permits one cold fallback with its own budget; no recursive fallback |
| Breakdown (full and partial), merge-gate FIX generation, plan split and tech tree | Same stage call; the rejected answer's reason follows its prompt (`include_answer_redraft`) | Shared `answercheck.Ask`, 2 calls: one re-ask, made only while the stage's deadline fits another call as long as the first; a failed agent run is never re-asked |
| Transport / activity retries | Retry a failed invocation or crash-safe activity, not rejected work | Transport policy and Temporal RetryPolicy; bounded separately by stage/activity deadlines |

A FIX starts with its full FIX prompt. The FIX prompt, like the ordinary
implementation prompt, has the agent run only the tests that cover its change,
once, through `hashd test`; for a merge-gate repair that means the failed test,
because hashd's test and merge gates run the broader verification again after
the commit. Subsequent attempts use the normal implementation resume/fallback
machinery and timeout setting. A session that is missing or whose context is
exhausted is cleared and the attempt runs once more fresh, with the full
prompt; only a fresh attempt that also fails ends the run. The planner's resume
falls back the same way. Committing clears the implementation session for the
next micro-commit. Neither resume nor retry authorizes another FIX.

Normal and final review share verifier repair and session replacement handling.
The invocation shape changes to resume; the originating reviewer role retains
its configured agent, model, effort and timeout. Final review starts cold across whole-branch review rounds.

Stage deadlines bound agent invocations; activity deadlines also cover wrapper
work and retries. They are different bounds, not duplicate settings. Resume
stages share their base setting. Existing activity deadlines are unchanged:
review uses its configured timeout with the review floor and activity margin;
final review has a 7,200-second activity cap. Output repairs and transport retries
share the remaining activity time; attempt limits do not guarantee a fresh full
timeout for every nested retry. Discovery has its own invocation and activity retry budgets; see the deadline inventory.

---

## Phase 4: Merge

**Default: direct merge to main.** For external review, use `hashd pr create`; merge the reviewed PR in configured PR mode or with `hashd merge --pr`. The supported forges are listed in [docs/FORGES.md](docs/FORGES.md). The forge is auto-detected from your git remote or set explicitly via `forge:` in config.yaml.

```mermaid
flowchart TD
    READY[Ready to Merge] --> DEFAULT["hashd merge -y\n(direct merge to main)"]
    DEFAULT --> MERGE_MAIN[Merge to main\nconflict resolution up to 3x]
    MERGE_MAIN -->|Conflicts unresolvable| HITL[Escalate to human]
    MERGE_MAIN -->|Success| ARCHIVE

    READY -->|"hashd pr create\n(opt-in for external review)"| PR_CREATE["hashd pr create\nCreates PR, sets pr_open"]
    PR_CREATE --> EXTERNAL[External PR review\nCI checks, team review]
    EXTERNAL -->|"hashd reject: preserve PR,\nappend one FIX and resume"| FIX[Existing implement/test/review loop] --> EXTERNAL
    EXTERNAL -->|Approved| PR_MERGE["hashd merge\nauto-rebase if needed"]
    PR_MERGE --> ARCHIVE

    ARCHIVE[Finalize documentation\nisolated SPEC / REQS commit and publication] --> CLEANUP[Finalize story and clean up worktree\npreserve if removal is refused]
    CLEANUP --> COMPLETE[Complete]
    ARCHIVE -->|Failure| RETRY[Keep prepared work\nretry hashd merge]
    RETRY --> ARCHIVE
```

**Test verdict cache.** What verifies a rebased tree is the Post-rebase check below. A project test command's verdict is recorded under the project's `gate-receipts/` directory, one file per key. The key is the git tree of everything the command could observe (tracked changes and non-ignored untracked files, written through a scratch index so the worktree and its index are untouched), the argv with its working directory relative to the worktree root, and the resolved path and content digest of the executable argv[0] names there. Workstream, branch, destination SHA, worktree path and timeout are not part of it, nor is HEAD outside the clean-HEAD form below. When the per-commit fast check recorded the verdict, the key also carries the sha256 of the touched-file list it was handed: such a verdict is reused only for the same command, content and touched set, and never matches a full-command lookup. A checkout whose tree cannot name its content (a `.gitattributes` file or a converting attribute, `core.autocrlf` other than false, `core.filemode=false`, `core.symlinks=false`, `core.ignoreCase=true`, an assume-unchanged or skip-worktree index entry, or a submodule gitlink) is keyed by its HEAD commit instead, and only while the tree the worktree holds, written the same way through a fresh scratch index from every non-ignored file's bytes, is HEAD's tree; no stat data is consulted. A checkout with `core.ignoreCase=true`, whose tree would fold a new path into a tracked one, is never keyed that way. That key also carries a fingerprint of every HEAD path as it sits on disk, read without git's conversions (a file's bytes and permission bits, a symlink's target, and a checked-out submodule's own clean HEAD and fingerprint taken the same way; any other gitlink state is a miss), so an unchanged checkout still reuses a pass and any uncommitted byte is a miss, including one git normalises away (a line ending). A verdict is recorded only for a run that completed and left the key unchanged, with its complete output kept as captured (project-env secrets are still scrubbed by exact value through `commandexec`; credentialed URLs are refused up front by `gitnet.RefuseCredentialedURLs`), its duration and where and for which workstream it was recorded. The latest verdict for a key wins, and only a pass is reused: a recorded fail never short-circuits a run, and a pass is reused only within seven days of recording and when its recorded duration fits the reusing site's test timeout. Expired receipts are ignored, not pruned. Only baseline commit associations (`commits` in the verdict index), the verdict files they hold, and the `content` entries that point at those files are evicted; execution records, story evidence, transcripts and `test_result` metadata are never deleted. When a story ends (close, close without changes, abandon, or its archive's completion after a merge), the verdict files its workstream recorded (`provenance.workstream_id`) are deleted and the `content` entries pointing at them cleared, except those still named by an unfinished workstream's references ((c) below) or by a commit association, which stay with the housekeeping sweep. A baseline commit association is kept while any of these holds: (a) it matches the current observed tip of an applicable branch on its repository (the configured base branch, or per repo in multi-repo, and each unfinished workstream's target branch); (b) it matches an unfinished workstream's recorded base (`base_sha`); (c) its verdict reference is named by an unfinished workstream's `BaselineSource` (`verdict_reference`), `BaselineAcceptance`, `MergeGateAcceptance` baseline source, latest passing `post_rebase_check` row (`test_evidence` or carried `pre_rebase_pass`), or `merge_landed` row (`verdicts`); or (d) its verdict record was recorded by an unfinished workstream (`provenance.workstream_id`), where unfinished means any non-terminal stage (or a non-terminal linked story) or a merged workstream whose post-merge archive is unfinished. Any undecidable case (an empty or `NeedsObservation` tip, an unresolvable branch, or a failed read) is kept. Once none of (a) through (d) holds, the housekeeping sweep (`RunHousekeepingSweep`) reads retention through the read-only project database handle while holding the verdict store's writer lock and, under that lock, deletes the verdict file under `records/` unless a retained association or (c) still uses it, and then removes the association and every `content` entry that points at that file; an association whose verdict file is missing is removed by the next sweep unless it is retained or any repository is undecidable. A missing verdict file is a miss everywhere, including when a landing records its verification: the landing is recorded without that verdict and nothing fails, and the next provisioning, retry, or pass reuse at that commit runs the tests. A record file under `records/` that exists but cannot be read or decoded is likewise a miss everywhere, and is reported once per server process as a log warning naming the file. The merge gate's suite and its post-rebase leg, and post-rebase verification on the landing, PR and resolve paths (the gate's command and test-kind required checks), read and write the cache; build commands are never cached. Narrowed post-rebase verification reads the store twice: before the rebase it looks up a full-command pass for the pre-rebase tree as its proof, and its fast check reads and writes its verdict under the fast-check key. When the fast check is selected, that proof also comes in a paired form for the plan's last micro-commit M: a passing test-stage run of the merge gate's own command for the workstream whose execution names M (the full leg), paired with a later passing test-stage fast-check run for the same workstream and M keyed to exactly the tree the rebase judges (the fast leg), both records admitted under the store's own reuse rules -- age, timeout fit, exec environment. The fast leg's tested commit must be the judged commit's parent, and the full leg's that same commit or a branch head the workstream's recorded clean sync rebases alone carried to it (`LookupStageMicrocommitPass`'s carried answer for the parent). A carried full leg pairs only with a fast leg handed both sides' paths, the base's taken from the merge base the full leg's tested commit sat on: the proof keys the judged tree's fast check with that list, as the test stage keyed the fast check standing in for the carried pass, so a fast pass handed the branch's paths alone never matches. The judged commit is also cross-checked against the newest commit the project's chain recorded for M, so it is M's own commit and not any replacement that merely shares the pair's tree and parent, and a rebase between the two passes that was not a recorded clean sync rebase, a rebase between the fast leg and the judged tree, or one over the recorded commit breaks the pairing. The fast leg's execution must carry the test stage's fast-check site, so a fast pass any other site recorded never pairs. A verification that narrows on the pair records one `test_verdict_reused` row naming both of its passes and, for a carried full leg, the rebase range it was carried across: its tested commit and the judged commit's parent. The merge gate's own suite, when it needs no rebase, accepts the same pair, a carried one included, in place of running its command: a full pass recorded for exactly the tree it judges is reused as always, and when none is, the pair stands in, recording the same row and leading the gate's stage log with the same note. The gate's judge-requested re-run, a recovery verification and a FIX's required-verification command never consult the pair, and a pair-answered suite does not discharge a pending required verification: its recorded command runs even when it matches the configured suite. The per-commit test stage's test phase reads and writes it too, for the impl-phase test command and an automatic FIX's test-kind required verification, keyed by the argv run from the worktree root; its build phase and a build-kind required verification are not cached, and a run that exits non-zero but passes through baseline exclusion is recorded as a fail. The committed-breakage probe and the merge-gate base comparison read and write it as well. They look up the revision they would test before creating their throwaway worktree, with the key a fresh checkout of that revision would get, computed without a checkout; the lookup is a miss, and the site creates its worktree and runs, when that revision would be keyed by clean HEAD (a `.gitattributes` file or a converting attribute or setting, case folding, or a submodule gitlink) or when argv[0] resolves to a path inside the checkout. A verdict's provenance records which key form it used. Every reuse records a `test_verdict_reused` timeline row naming the command, the key form and its tree or HEAD commit, where and by whom the pass was recorded, and when. A reuse whose row cannot be recorded is not a reuse: the command runs as on a miss. A pass recorded by a runner other than a stage is reported by that runner and trusted on reuse. `hashd test [--] <command...>` also writes the cache: it runs the command in the current directory of a git worktree, computes the key before and after the run with the same key function, and posts a completed run whose key did not change to `POST /test-verdicts` with site `hashd test`. A report whose key carries a touched-file digest is refused, since `hashd test` never computes one. Its pass is reported by whoever ran it. The server attributes such a verdict only from records it holds, and the two attributions have separate conditions. The workstream is attributed when the request's forwarded run identity names a workstream whose live `runner_run_id` is that run; otherwise the verdict is attributed to no workstream and no commit. The commit is attributed, on top of that workstream, only when an implement-stage invocation is registered for it and its recorded micro-commit selection resolves; a live run outside implement, or one without a selection, keeps its workstream attribution with no commit.

### Merge Modes

Newly created PR bodies include the stored plan's microcommit/AC mapping and
referenced criterion text as a **creation-time snapshot**, not delivery or review
proof. Missing mappings remain explicit. When the target repository currently
has `tests_skipped` enabled, newly created PR bodies also disclose that hashd
did not run the repository's tests because repository settings skip them;
clearing `tests_skipped` omits the notice on subsequent PR creations, and other
repositories are unaffected. Adoption and later pushes preserve the existing PR
body; creation does not post a separate review comment.

The merge mode defaults to direct and is a project setting (`merge_mode: pr`); a merge request can ask for the PR route once. Creating a PR is its own operation and stops at PR review. Merge on the PR route requires an existing PR. An explicit merge request may identify one already on the forge before refusing; discovery passes its linkage to begin without persisting adoption until after the status read, without announcing a merging state or dispatching a workflow for a missing PR. Availability reads never query the forge for this prerequisite.

Merge routing contract -- one route per merge, decided by the server:

- A merge takes the PR route when the project/repository `merge_mode` is `pr`, when the request names `--pr`, or when the workstream has a linked PR; otherwise it merges the local branch tip straight to the base branch (a project with no forge PR). A workstream with a PR merges only through it: there is no per-merge route past the PR.
- `--pr` asks for the PR route.
- `strategy` (REST) / `--strategy` (CLI) overrides `pr.merge_strategy` for one PR merge and changes no setting. Dispatch refuses, before anything is written, an unknown strategy, a strategy on a merge that lands the local branch tip, and one the workstream repo's forge cannot honour (the same capability check as the settings write), naming the forge. An abort takes none.
- Recovery routes retain their routing, but a linked or discovered PR is read before conflict recovery. A workstream already `merged` goes straight to archive.
- The merge is offered only when it can proceed, and dispatch refuses exactly where the offer is withheld (one decision): no PR in PR mode, unpublished local work, or -- for `pr_open` / `pr_approved` -- a change request or a PR the forge does not report ready, judged on a running PR watch's stored read of the PR's current head (never a forge call; up to one poll interval behind, and a refusal asks the watch to read again). A stopped watch's read decides nothing: the merge judges the forge live and starts the watch again. A conflict, mergeability not computed yet, and a PR merged on the forge are admitted: the merge handles them. The refused row's `next_action` names the way forward (`create_pr`, `pr_push`, `reject`); a wait names none.

PR merge options: `pr.merge_strategy` (`merge`, the default, `squash`, `rebase`, `rebase_merge`) and `pr.delete_source_branch` (true or false; unset deletes the source branch in forge completion mode and sends each forge's own call in hashd mode) are project settings read into the merge profile, and the PR merge passes them to the forge's completion call. Each backend reports the strategies and the deletion it can honour (`forge.Capabilities`), and one check refuses anything else, naming the forge: the project config write (a `pr.*` or `forge` change that would leave an unsupported combination is refused before it lands), merge dispatch, and every backend's `MergePR` before any forge call. GitHub, GitLab: `merge`, `squash`, `rebase`; Bitbucket: `merge`, `squash`; Gitea: all four, no deletion; Azure Repos: all four. The default reproduces the forge calls made before the settings existed. A completed squash records the observed source-to-squash transformation through the shared transactional writer before source cleanup, using the authoritative completion evidence retained by observation and landing checkpoints. A requested strategy alone does not establish completion. Each origin is `combined`, including a one-commit squash; the result tip remains the squash commit even when the forge creates a distinct final merge commit. The landing retains both identities. Missing evidence or a recording failure produces the durable transformation diagnostic without blocking closure or cleanup.

#### Who completes a PR: `pr.completion`

`pr.completion` (project scope) says who completes an approved PR. `hashd`: hashd rebases the branch onto its base, re-runs the merge gate, publishes the result and asks the forge to merge -- what every PR merge did before the setting. In `hashd` mode a merge the forge accepted counts as landed only when the forge reports the PR merged; a forge that only scheduled it returns the workstream to its PR state, and the PR watch, or the next `hashd merge`, completes it once the forge reports the PR merged. `forge`: the forge completes the PR, at the head hashd's merge gate passed on, and hashd never rewrites the branch once a person has reviewed the PR, because a branch policy that resets reviews on push would throw those reviews away. Unset is the forge's own default: `forge` on Azure Repos, `hashd` on every other forge. `forge` needs a backend whose PR read reports every human review -- a change request nobody approved included -- and whose merge call holds an expected head: Azure Repos and GitHub (`TestForgeCapableBackendsReportEveryHumanReview` proves each). GitLab, whose MR read names reviewers without their review state, Bitbucket and Gitea refuse it, naming the forge, at the config write and at merge time. `forge_autocomplete`: as `forge` -- the same rewrite rule and surfaces -- except that where hashd would ask the forge to complete the PR it sets the forge's auto-merge instead (`Forge.SetAutoMerge`), at the head hashd's merge gate passed on and with the merge's completion options, and the forge completes the PR once its own policies pass. Only `hashd merge` sets it, in every autonomy mode, so no mode gains a merge it did not have (`TestAutoMergeIsSetOnlyByHashdMerge`). Azure Repos only: GitHub's `gh pr merge --auto` skips `--delete-branch`, so `pr.delete_source_branch` could not be honoured there, and every other forge refuses it as it refuses `forge`. `forge.EffectiveCompletion` is the one decision; every reader below takes the mode from it.

**Auto-merge** (`forge_autocomplete`): a forge whose policies already pass may complete the PR at once, and the merge lands as in forge mode. Otherwise the workstream returns by the merge-abort edge to the PR state it came from, and a notice stands: "Auto-merge set on PR #N; the forge completes it when its policies pass" (operation `pr_auto_merge_set`, source `mergeflow.merge.auto_merge_set`). When the forge completes the PR, the PR watch archives the workstream as it archives any PR a person merged on the forge; before the watch sees it, `hashd merge` reads the PR before any merge work and reconciles its evidence, closure and archive without withdrawing auto-merge. Auto-merge holds no head, so every push hashd makes to the PR's branch first withdraws it (`Forge.ClearAutoMerge`, read first: a PR with none set is left alone) and withdraws the notice; a withdrawal the forge refuses or leaves unconfirmed refuses the push (`mergeflow.merge.auto_merge_clear_failed`, saying whether the forge refused or did not answer), and the next `hashd merge` sets it again once the gates pass.

What the merge waits on: in `forge_autocomplete` a check still running, or a forge review policy not yet answered, is the forge's to wait on, so neither stops `hashd merge` from setting auto-merge (`mergeflow.AutoMergeAdmits`, taken by the merge's admission and its `start_merge` row on the PR watch's snapshot, the `pr_open` check and the merge's pre-write read). On Azure Repos, whose readiness stays on the aggregate of its checks and reviews, the rule reads the status read's `policies`: one typed row per blocking policy evaluation, its merge check and a draft. A definite no at the head still stops it as in forge mode: a failing check, changes requested, blocking threads, a conflict, a check that needs queueing, or a review only hashd counts (`pr.min_approvals`, which no forge policy waits on). After the initial forge read confirms the PR is open, the merge withdraws an auto-merge an earlier merge set before its remaining checks (`RunMergeBegin`). Merged, closed, failed and stateless initial reads make no auto-merge call. The notice is retired once the PR is seen merged or closed -- by the merge, by `hashd merge`'s `pr_open` check or by the PR watch.

Every exit from `pr_open`, `pr_approved` or `merging` (where the merge leg sets it, as its last act) that abandons the intent to merge withdraws the auto-merge first. The operator's routes -- reject, close, abandoning the story, reset, replan, the generic transition, and an answer to a judge CANT_TELL question that picks close or replan -- clear it before they take the project lifecycle lock, since the clear is a forge write, and check again under the lock from the database alone: a clear that did not land, or a merge that set auto-merge again in between, refuses the exit with nothing moved, naming the PR and the retry. Removal clears before it closes the PR and goes ahead with a warning and a `pr_auto_merge_clear` row when the clear does not land, as it goes ahead past a close failure. A run whose merge gate ends the PR state, and a publish conflict routed to `merge_conflicts`, clear first too. `TestEveryPRStateExitClearsTheAutoMerge` lists every exit edge out of those three states with the functions that fire it, or, out of `merging`, why the PR it leaves holds no auto-merge: the leg is admitted only from a PR state and returns there, so the other stops out of `merging` fire before the set or for a merge that never had one. A project in any other completion mode makes none of these calls. Because no other mode withdraws an auto-merge, `pr.completion` cannot leave `forge_autocomplete` while any PR still has one set: a config set, a reset of the key or a reset of every override is refused (`forge.completion.auto_merge_standing`), naming each such PR and its workstream, until each is merged, rejected, reset or closed. **The mode's limit:** a push made outside hashd after auto-merge is set can be completed by the forge without hashd's merge gate -- Azure Repos' auto-complete holds no head (INFERRED from its API) and the PR watch only reads. A branch policy that resets reviews on a push narrows this; hashd cannot enforce one.

**The rewrite rule** (`mergeflow.rewriteAllowed`): in hashd mode hashd may always rewrite the PR's branch. In the forge modes it may while the branch has no PR or no person has reviewed the PR -- a review is approved or changes requested from a reviewer who is not a bot (forge-declared or matched by `review.bot_identities`); a comment is not one -- and after a review only for a requested rewrite: an operation the operator asked for that rewrites the branch by its nature (AI resolve, replan), so the forge resetting the reviews is what was asked for, and nothing further is asked. Automatic rewrites stay review-protected. A PR read that fails, or one that does not report every review, is not "no reviews": it refuses, a requested rewrite included. Every function that publishes a workstream branch takes the rule's decision, so each caller supplies one (`TestEveryPushSiteAsksTheRewriteRule` holds where it comes from; the runner's per-unit commit publication, which the server does not hand completion facts, is the one listed exception). A push the rule does not let rewrite publishes only commits on top of the PR's head -- one that would replace it is refused -- and is not held back for being behind its base, since an approved branch is not rebased onto a moved base and the forge reports its conflicts.

What that means, per path, once a person has reviewed the PR in forge mode:

- `hashd merge` of the approved PR does not rebase, re-test a rebased tree or push. A conflict the forge reports parks the workstream at `merge_conflicts` with the stop "PR with N human reviews conflicts with <base>" (`mergeflow.merge.approved_conflict`). Otherwise the merge gate runs on the PR's head (a gate that changes the branch stops instead of publishing, `mergeflow.merge.rewrite_after_review`), and the forge is asked to complete exactly the head hashd verified (`MergeOptions.ExpectedHead`: Azure Repos `lastMergeSourceCommit`, GitHub `--match-head-commit`). A head pushed outside hashd since then stops as "Head changed since verification" (`mergeflow.merge.head_moved`), back at `pr_open`. A person's review that arrives while the merge prepares a rewrite is caught at the push: the push re-reads the PR's reviews and refuses (`mergeflow.merge.rewrite_after_review`), and that stop's next steps are the forge or `hashd reject`, since only AI resolve and replan are requested rewrites.
- The `pr_open` check does not send a forge-reported conflict to the automatic rebase loop: it parks the workstream at `merge_conflicts` with the same stop.
- `hashd pr push`, `hashd pr create` and the merge-for-PR leg push the new commits without rebasing onto a moved base; `pr push` says so in its outcome.
- AI resolve (`hashd merge <ws> --ai-resolve`) is a requested rewrite: publishing the resolution rewrites the branch and the forge resets the reviews, and it asks for no acknowledgment. The AI-resolve row stays offered with a note naming the reviews the resolution resets. When hashd cannot tell whether anyone reviewed (a failed or incomplete PR read, a `pr.completion` the forge cannot honour) the admission refuses with `mergeflow.resolve.rewrite_refused` and nothing changes. The admission judges on the PR watch's latest read, or reads the PR when there is none; the resolve's push asks the rule again, its lease refusing a head that moved.
- Replan (`hashd replan`, full or `--from-commit`) and `hashd reset` restart the plan, so they close the workstream's PR and remove it from the workstream before their reset (**A restarted plan removes the PR**, below). The rewound branch is then published with no PR on it, still through the rule and with the lease of the origin head the reset observed.

**A restarted plan removes the PR.** A workstream has a PR only while its plan is complete. `hashd replan` (full or `--from-commit`) and `hashd reset` restart the plan, so each takes the workstream's PR off it, under the project lifecycle lock and before it touches the code or the plan (`api.retireLanePR`). The PR is read on the forge: an open one is closed with a note naming the verb (`mergeflow.ClosePRWithNote`), and one already closed there counts as closed, with no close asked. At the PR-closed stop the close is already recorded, so the verb retires that decision and asks nothing of the forge. The removal is one `pr_state_changed` timeline row ("removed from the workstream") written with the cleared `pr_url` and `pr_number`, and the PR watch is stopped with its standing condition. The PR step then opens a new PR from the same branch, as for a workstream that never had one. A PR that reads neither open nor closed, a failed read, or a close the forge refuses or never confirms refuses the verb (`replan.pr_close`, `reset.pr_close`) with the workstream as it was. A close an earlier attempt failed to confirm stops standing when the PR is removed. A failure of the verb after the removal says the PR was closed and removed, and that rerunning the verb continues without it. A reject at the PR step keeps the PR: it is a fix on a finished plan.

`GET /workstreams/{id}` carries `pr_completion` (`mode`, `source` default/configured, `human_reviews`, `rewrite_allowed`, `auto_merge` -- whether the forge will complete the PR, from the PR watch's latest read -- and the server's sentences), which `hashd show` prints under the PR line. In forge mode the forge's own build validation covers the merged result; hashd records that the forge completed the PR, with the landed commit, on `merge_landed`.
- A merge from `pr_open` / `pr_approved` that stops before landing returns to the state it started from, except where merging always goes: a merge conflict to `merge_conflicts`.

`merge --wait` follows the dispatched execution through documentation finalization,
even when the workstream already reads `merged`; blocked or failed finalization
returns a nonzero exit. `--pr --wait` may return at a PR review/CI gate while that execution
is still running.

A cancel that takes effect only after the merge has landed leaves the workstream
`merged` with the archive not run or not finished. The local section does not
stop for a cancel once `merge_attempt` begins and the PR merge does not stop for
one at all, so a cancel requested while either runs lands here, as does one
that stops the archive or its wait for the lock. The merge reports success,
records a work-in-progress stop saying the cancel arrived after landing, and
does not undo its admission. Re-running `hashd merge <ws>` finishes the
post-landing steps. When the archive ends in error under the cancel, the stop
carries that error, since a cancelled git step can read as a failure; a re-run
that fails the same way shows the archive failing on its own. A story-link
refusal keeps its own report.

The forge platform is auto-detected from the git remote URL, or set explicitly in config.yaml (e.g. `forge: github`, `forge: bitbucket`, or `forge: gitlab`).

A forge merge that times out, or that gets a server error or a dropped connection back, is not a refusal: the forge may still have done the merge. Hashd reads the PR before it does anything else (`mergeflow.runForgeWrite`). If the PR shows merged, Hashd records its own PR landing, with the merge commit that read reported. If the read fails, Hashd stops. Otherwise it retries the merge under the push retry policy: at most 4 attempts, waits of 2s, 4s and 8s, a retry skipped if it would not finish before the activity's deadline, and the PR read again before each retry. Each wait shows up as `stage_changed` progress while `runner_stage` stays `pr_merge`. Each step records `pr_merge` again first, and a forge read in flight records it again quietly on the `timeouts.workflow.heartbeat_interval` cadence until it returns, which restarts the housekeeping failsafe's clock: a live merge is not reaped while it retries, and a merge whose worker died is still reaped. A merge left unanswered records a `pr_merge` failure that says the forge did not answer, gives the attempt count and the forge's last response in full, and offers `hashd merge <ws>`. A merge the forge actually refuses is recorded as a refusal. A forge CLI that resends a failed write itself and cannot be told not to -- glab (up to 6 sends after a server error) and bkt (up to 4 after a server error or a transport failure) -- is held to the same bound: whatever its last answer, every send it may have made counts against the bound, so no hashd retry follows once they reach 4, and its refusal is read before it stands, because an earlier send may have landed. That count is a bound, not a record of what was sent: a report gives the attempts hashd made, and beside them `max_sends`, the most requests its CLI's own resends may have made. For Bitbucket, the PR lookup that verifies a create reads every open PR, not bkt's default first 20.

After a successful forge merge, Hashd best-effort posts the captured final
review's verdict, confidence and findings to the PR. The latest final-review
attempt must have a verdict whose recorded diff identity matches the prepared
base/head trees, and the forge must confirm the merged PR's source head matches
that prepared head. Missing, malformed or inapplicable evidence skips the comment
with a diagnostic; it never implies approval or changes the merge result.
Local merges post nothing. Delivery runs within the existing merge activity,
without automatic backfill on archive/reentry. A comment the forge does not
answer is checked and retried under the same policy as the merge: before each
retry, `HasPRComment` reads the PR's top-level comments for the exact body, so
a comment that landed is not posted again. `runner_stage` stays `pr_merge`
until the comment is done, so the merged workstream reads running, and its
waits narrate on `stage_changed` as the merge's do. A refused comment is only
logged. A comment still unanswered after the retries, or when a cancel lands
during a wait, records a failed `pr_review_comment` `operation_result`
carrying the forge's last response, the attempt count, the comment text and
the forge command that posts it again. The note posted before a PR close
(after a local merge, or on workstream removal) gets the same check and retry,
and stays best-effort. The close after it is checked and retried the same way,
with a status read showing the PR closed, and never posts the note again.
After a local merge the note and the close narrate their waits on
`stage_changed`; a note still unanswered records a failed
`pr_close_note_after_local_merge` `operation_result`, and a close still
unanswered the failed `pr_close_after_local_merge`, each with the attempt
count, the forge's last response and the forge command that makes the write
again. A signed-in credential failure stops the comment, or the note and the
close, with no further forge call: its failed `operation_result` carries the
credential's own title, explanation and sign-in help, and the merge stands.
One that stops the read confirming a PR merge the forge accepted records a
failed `pr_merge_commit_read` the same way, and the merge returns to its PR
state unrecorded. On
workstream removal it runs on the request: the workstream is already
deleted, so a note or close still unanswered records a project-scoped failed
`pr_close_note_on_remove` or `pr_close_on_remove` `operation_result` naming the
workstream, with the same evidence, and the close is also a cleanup warning
that says the forge did not answer, never that it refused. Each of these
records, and the merge's own, is written on a context the activity's deadline
cannot take down, so a verification read that ran into it does not cost the
record.

Merge preparation holds `mergelock:{project}` through rebase, at most one AI
conflict resolution, full verification of the resolved tree, and publication
and merge. `merge.ai_rebase` defaults to on. Resolution or verification failure
stops the workstream with its Diagnostic and releases the lock. The resolution gets
no new review and never rejoins the queue. Each attempt records lock hold time,
clean or conflicted preparation, resolve rounds and verification executions.

Before merge work, `RunMergeBegin` reads `forge.GetPRStatus` for every linked or discovered PR from `pr_open`, `pr_approved`, `ready_to_merge` and applicable recovery routes. Admission into `merging` is the only preceding change; discovery reads persist no adoption. The runner holds the workspace for inspection and defers checkout rebuilding, setup and rebase recovery until the open-PR decision passes. External landing and archive prepare repository custody without healing or setting up the story checkout. A merged result reuses the external landing and locked archive, including canonical `pr_merged_on_forge` evidence and its story closure, and succeeds only after both complete. It selects no final review and runs no rebase, gates, push, auto-merge call or forge merge request. The no-push archive still fetches the current documentation base; it burns requirements there and fast-forwards only an unchanged local destination that is contained in that base. A stored merged observation admits reconciliation without final-review currency or publication prerequisites. Every API-dispatched live-open result rechecks those prerequisites before any mutation, even if the watch changes its observation after admission. An open result keeps the PR loop, locked approved merge, publication checks and completion modes.

### Merge stop inventory

A merge that ends without merging owes one durable, workstream-linked record of why, and so does a merge whose cancel arrived after it landed, which reports success without its post-landing steps. The message it returns dies with the client that was attached; the record is what stands. The census in `server/internal/temporal/workflows/merge_stop_exits_test.go` (`mergeStopExitCensus`) enumerates those exits and drives each one through the workflow. Where the workflow records the row itself, the census fails any exit that hands back a message and no row; where the row goes down inside the activity, it asserts the workflow adds none of its own. A second, thinner write would supersede the report that has the evidence.

The begin-preflight exit includes closed, failed and stateless initial PR reads. It restores through `MergeAbortTarget`: back to the admitted PR state, or `ready_to_merge` for other origins. Closed reads record the existing closed stop; read failures identify the PR and original cause and offer `hashd merge <ws>`. Credential refusals retain their credential-specific handling. An open-to-merged race in the PR loop uses the same external reconciliation; a later already-merged publication refusal still restores its admission origin and offers the working merge retry.

**Outcome class** is which standing-record surface the row lands on: `fault` records an `operation_result` `failed`, `work-in-progress` a `blocked`. Which surface each of those reaches, and how long the record stands there, is stated once under **Stopped-operation records** in the state model. A third value, `decided inside the activity`, is neither -- one return site can carry either class depending on which leg inside the activity stopped (`runPRApproved`'s `!approved.OK` return is a fault for a failed push or a refused forge merge and a note for a pre-merge rebase conflict), so the class is pinned where it is decided, by the mergeflow test the census entry names in `pinnedBy`.

**Recorder** names which of the three writers puts the row down. `MergeRecordStop` is the workflow's own recorder leg, and the only one that can record work-in-progress. `MergeLogError` is the fault choke (`mergeflow.RecordMergeError`), whose outcome is fixed at fault rather than taken from the leg. "the acting activity" is the activity's own `FailMerge`, inside the activity itself.

| exit | outcome class | recorder |
|---|---|---|
| begin reported the workstream missing or a preflight failed | decided inside the activity | the acting activity |
| the autonomy gate paused the merge | work-in-progress | `MergeRecordStop` |
| a merge carrying a merge strategy routed local | work-in-progress | `MergeRecordStop` |
| the conflict resume found a human merge in progress | work-in-progress | `MergeRecordStop` |
| the push that updates the PR failed | decided inside the activity | the acting activity |
| the conflict resume did not converge | work-in-progress | `MergeRecordStop` |
| the pr_open route carries no PR number | fault | `MergeLogError` |
| the PR status read failed | fault | `MergeLogError` |
| the PR was closed without merging | fault | `MergeLogError` |
| the forge requested changes | fault -- at head only; a stale or undated verdict records work-in-progress, and a branch holding commits the PR has never been shown keeps whichever of those classes its head test gave it while the record is worded as unpublished work, see the head test below | `MergeRecordStop` |
| the auto-rebase bound was exhausted | fault | `MergeLogError` |
| a rebase is needed and the workstream has no worktree | fault | `MergeLogError` |
| an approved PR conflicts and hashd may not rewrite it | decided inside the activity | the acting activity |
| the auto-rebase failed | fault | `MergeLogError` |
| the PR is not ready to merge yet | work-in-progress | `MergeRecordStop` |
| the pr_approved route carries no PR number | fault | `MergeLogError` |
| another merge held the project lock before the PR merge | work-in-progress | `MergeRecordStop` |
| the locked PR merge did not merge | decided inside the activity | the acting activity |
| another merge held the project lock before the local merge | work-in-progress | `MergeRecordStop` |
| the operator cancelled the locked local merge | decided inside the activity | the acting activity |
| the locked local merge did not merge | decided inside the activity | the acting activity |
| the operator's cancel arrived after the merge landed | work-in-progress | `MergeRecordStop` |
| the operator force-cancelled the locked merge | work-in-progress | `MergeRecordStop` |
| another merge held the project lock before the archive | work-in-progress | `MergeRecordStop` |

#### Runner loss during Merge

When a runner's last event stream detaches or its heartbeat expires, an open Merge leaves the chute. Hashd ends that execution, withdraws its request or grant, and closes a merge lock run owned by it. The workstream shows a merge stop naming its offline runner. The placement, checkout and recorded evidence stay. An orderly server shutdown follows the normal restart hold. A runner's return leaves the old Merge closed. Press Merge again to observe an existing landing, finish an unfinished archive from its recorded progress, or join the back of the chute for a fresh merge against the current target. The archive inside a Run follows Run's runner-return rules.

#### A dead merge

A merge whose worker died -- a server killed mid-merge -- reaches none of the exits above. The housekeeping sweep's merging failsafe records `stage_timeout` and `run_failed` once the merging substage passes its threshold, and then recovers the workstream when the merge is dead. `acquire_lock` is the exception for new-rule FIFO attempts: a merge waiting there for its turn is never failed or recovered while its `merge:{project}:{ws}` execution is running (a read that fails counts as running), so its threshold applies only to an orphaned stamp, one whose merge workflow is gone. Dead means all three hold: a failure of the current merging substage is recorded since that substage was entered, under the current merge's admission (a stamp the merge before it left does not count), the `merge:{project}:{ws}` run has no pending activity, and the `mergelock:{project}` run held for that exact merge run has none either. A merge whose record is already gone cannot be running, so a lock it abandoned, one parented by this workstream's merge ID, is still judged and closed as its own. A merge parked on its lock child shows no activity of its own, which is why the lock is judged with it. A lock held by another workstream's merge is not this workstream's and is never touched. A read that fails is not dead, and the sweep tries again next time. The record is judged again after the workstream: a new admission means the workstream is another merge's now, and a workstream that left `merging` or entered another or the same substage again under the same admission has moved past the failure judged, so it is left alone.

Recovery closes the merge run, then the lock run held for it, each by its exact run ID and by terminate rather than cancel: a cancel is delivered to workflow code, which would run the merge's admission undo and the lock section's cancellation wait after the workstream had already moved. The merge goes first because closing the lock child under a live parent would wake the parent into that same undo. The lock is then judged from a read taken after the merge closed: a merge about to start its lock child shows no activity, so the lock can be taken between the first read and the terminate, and a closed parent starts no child. A lock found executing then leaves the workstream at `merging`; a newer merge run leaves it to that merge. A merge that has no record by then (its terminate found nothing) is gone, not replaced, and its lock is still closed. Each close is an `engine_cleanup` row on the workstream; a run already gone counts as closed. If the cleanup row cannot be written, the server logs the workflow ID and run ID and continues recovery. The row stays missing. This is the one place the server closes a `mergelock:` execution itself. The lock outlives its parent by design (`AbandonOnParentClose`), so leaving it would hold every merge in the project, this workstream's retry included, for up to the section deadline. Only when both closes succeed does the workstream leave `merging`, by the merge-abort edge for the state the merge was admitted from (read from the admission's `state_changed` row): `pr_open` and `pr_approved` return there, any other origin, or none recorded, to `ready_to_merge`. The merging stamp is then cleared. The exit and the clear hold the project lifecycle lock that merge admission decides under, so a retry cannot stamp its own substage in between and have it wiped. The closes run outside that lock, where the dead merge's own undo can return the workstream and a new merge be admitted; the exit checks, under the lock, that the record is still the one judged -- the newest admission, the state and the failed substage's entry -- and otherwise leaves the workstream alone. The sweep takes that lock without waiting; when another holder has it, the closed workstream stays at `merging` and the next sweep exits it. A close that fails leaves the workstream at `merging` for the next sweep.

The `stage_timeout` stays on the workstream's current errors, naming the stage, while that exit is its newest transition, so the operator sees why the merge stopped. `hashd merge <ws>` is then offered and admitted as usual.

`hashd merge <ws> --abort` is the operator's form of the same exit, for a merge the sweep has not recovered yet. It runs the same judgement and recovery and takes no other merge option. It holds the project lifecycle lock and the workstream's admission throughout, rather than the sweep's try-lock before the exit. A merge not judged dead is refused, naming the condition that keeps it alive, and nothing is changed. A merge that changes after the abort has terminated its runs stays at `merging`, and the abort reports the runs it terminated and the stage the merge is at.

```mermaid
flowchart TD
    STUCK["merging, substage past its threshold"] --> RECORD["failsafe: stage_timeout + run_failed"]
    RECORD --> JUDGE{"failure recorded, nothing pending\non the merge or its own lock?"}
    JUDGE -->|no, or unreadable| WAIT["left at merging; next sweep judges again"]
    JUDGE -->|yes| MERGE["terminate the merge run"]
    MERGE --> REREAD{"workstream read again:\nlock held for this merge executing?"}
    REREAD -->|yes, or a newer merge run| WAIT
    REREAD --> LOCK["terminate the lock run held for this merge"]
    MERGE -->|fails| WAIT
    LOCK -->|fails| WAIT
    LOCK --> EXIT["under the project lifecycle lock, if the admission is unchanged:\nmerge-abort edge to the admitted-from state\npr_open / pr_approved / ready_to_merge"]
    EXIT --> CLEAR["clear the merging stamp"]
```

**Rebase only on a forge conflict.** The `pr_open` check sends a merge to the auto-rebase only when the forge reports a conflict (`forge.PRStatus.Conflict`; what each backend reports as one: [docs/FORGES.md](docs/FORGES.md), section 5). Any other reason a forge withholds the merge on an open PR -- on GitLab a missing approval, a draft, unresolved discussions, a mergeability check still running -- is the not-ready stop above, work-in-progress at the `pr_open` gate. Its title, the merge reply and the dashboard row all read `PR open · merge blocked · <reason>`, where the reason names the forge and its blocker (`MergeBlocker`, for example `GitLab: required reviewer approval missing`); the detail keeps the forge's review, checks and mergeable facts.

#### The head test on a forge changes-requested verdict

The `pr_open` forge check blocks merging on rejection without changing state.
`hashd merge` checks the forge again without rerunning
agents; `hashd reject <id> -f '<selected review guidance>'` creates a FIX and
returns to `active`. Bare reject at `pr_open` and `pr_approved` folds the PR's
open forge threads and the bodies of current changes-requested reviews (those
submitted against the PR head, or undatable) beside the internal findings, with
or without `-f`; an edited `--findings-file` replaces that selection and reads no
forge. Other gates keep internal-only defaults, with forge findings opt-in
through `--include-forge`. `--no-local-findings` and `--no-forge-findings`
only subtract from that existing selection and may be combined. Forge omission
skips the forge read and excludes threads and review-level requests. Source
selection flags conflict with replacement findings (including empty files or
stdin); `--include-forge` conflicts with `--no-forge-findings`. Explicit
dismissals remain usable with replacements or omissions. A FIX still requires
findings or additive guidance; non-FIX gates refuse selection options.
Repeatable `--exclude-finding <ref>` (`exclude_findings` on REST) subtracts only the named stored identity from this reject. References must resolve within the target project and workstream before any mutation or forge refresh. A valid reference outside the selection removes nothing and never enables or loads its source. Exclusions record no ruling, resolve no thread and do not affect later rejects. They conflict with replacement findings, including empty files or stdin; explicit dismissals remain usable with replacements. Automatic selection and FIX thread bookkeeping retain identity even for duplicate wording; replacement Markdown matching is unchanged.

This separates a forge verdict from the operator's decision to assign more work.

An operator reject at `pr_open` or `pr_approved` fires the table's `reject` to
`active` with the FIX's plan in the same write, keeping the PR open.

One exit's class is not fixed by the leg. A forge `changes_requested` decision is classified by whether it is a verdict about the commit at the PR head, not by which reviewer issued it: `mergeflow.ClassifyChangesRequested` runs the test at the stop and records the answer under the `changes_requested_freshness` key, and `changesRequestedStop` picks the outcome off it. Why the test exists, and what the classification then drives on `runtime_status`, are stated in **The forge's reviewer, dated against head** in [Architecture: Current activity readers](docs/ARCHITECTURE.md#current-activity-readers). This is the merge side of that rule: which class the stop records, and therefore where the operator finds it.

| head test | the stop records | where the operator finds it |
|---|---|---|
| `at_head` | fault | the error surface, beside hashd's own reviewer's `request_changes` |
| `stale` | work-in-progress | the notice surface: the verdict refers to an older head and the forge has not cleared it |
| `undecidable` | work-in-progress | the notice surface, with the record stating that freshness could not be determined |

**Stale bot requests.** The same classification also reads the review rows it dated and collects every standing stale request a bot submitted: each row keeps the forge's own review identifier and the `review.bot_identities` result -- inherited, where a backend's verdict read cannot carry a field its status read matched on, from the status read's own decision -- and the collection rides the stop, the PR watch's notice and the served readiness (`stale_bot_requests`) beside the aggregate, never instead of it -- a stale bot request is evidence, not an input to the freshness test, and a human's at-head or stale request keeps every blocker and entry it has today. A stale bot request alone must never recommend a FIX: the objection is about code the PR no longer holds, and nothing an implementer writes dismisses a forge review. When the standing stale requests are all a bot's, the merge stop and its reply withhold the FIX entry and say what clears the block -- dismissing those reviews on the forge, or resolving them another way there -- without granting an approval or performing any forge mutation; beside a human's stale request the reply keeps its inspect-then-FIX advice while the record still names each bot review. The `hashd merge` preflight that judges the watch's snapshot refuses a bot-only standing request under its own source (`dispatch.merge.stale_bot_requests`), with the re-check as its only step and no reject row as its next action; the merge-time readiness refusal names the standing reviews beside whatever else is not ready. The PR watch's `changes_requested_undated` notice words the same account when its verdict read could name the standing bot reviews -- withholding its FIX entry only when the bots' requests are the only ones standing -- and the PR panel names the standing restriction beside its separate stale-request collection.

Every standing stale bot request is also a distinct `PRPresentation.stale_bot_requests` row, separate from current blockers and approval evidence. It carries the reviewer, copyable forge review identifier, full reviewed and head SHAs, and separate unresolved and resolved thread counts. A null count means evidence is unavailable; zero means the complete read confirms none. Only a forge-supplied originating review association in the verdict identifier domain establishes ownership: matching authors, commits or timestamps does not. Missing ownership prevents complete counts; missing resolution evidence withholds counts, and an individual unknown resolution withholds its owner's counts. Counts include resolved and outdated threads before finding filters: outdated does not mean resolved, and resolution never changes review freshness. The watch snapshot and the live readiness read carry the same evidence.

**Explicit stale review dismissal.** A person dismisses one request: `POST /workstreams/{id}/pr/dismiss-review` takes exactly one selection, `pr_key`, `review_id`, `reviewer`, `review_commit` and `head_sha`, all from current workstream evidence, and starts `prdismissreview:{project}:{story}`. Nothing dismisses automatically. `available_actions.pr_dismiss_review` is offered only with an eligible candidate, ownership authorization, owner forge credentials, an online runner, no hold and no competing work. The operation is available in solo and team; team uses its authenticated owner, and both execute with the story owner's forge credential while preserving the initiating operator separately. Concurrent duplicates are refused by execution admission and the Temporal singleton. The workflow reports running without changing the FSM stage, withholds conflicting execution and emits progress. It observes restart and reservation holds before its whole stage on the runner.

Immediately before every dismissal write, including a credential or uncertain-write retry, the runner rereads the workstream's PR identity, the open PR's head and `ListReviewVerdicts`. The selected head, review id, reviewer and reviewed commit must still match and satisfy the shared per-request eligibility rules. Comment-only follow-ups preserve the standing request. Changed, superseded, dismissed, human, current or unverifiable targets are refused without writing. GitHub alone supports the write. Its generated reason names the revalidated reviewed commit and PR head. Every acknowledged or uncertain write requires positive dismissal confirmation from that exact review; absence from the current verdicts is insufficient, failed confirmation stops, and a retry revalidates again before sending. Unsupported backends, permission failures, refusals and unknown outcomes surface actionable Diagnostics and durable terminal operation results.

Only confirmed dismissal lands an authority-fenced transaction recording the review identity, initiating operator and exact reason in the durable timeline and succeeded `pr_dismiss_review` result; publication follows commit. It requests a fresh PR watch read, whose ordinary `EvaluateReadiness` and `PRWatchSnapshot` evaluation decides remaining blockers and merge eligibility. It changes no approval, thread, finding, final-review currency or independent merge requirement. The dispatch acknowledgement confirms nothing; only a succeeded `pr_dismiss_review` result does.

**Triage findings.** `hashd pr triage <story> --project <project>` explicitly
starts a read-only investigation for an open PR, without prompts or a TTY. The
server authorizes the operator and admits work on the assigned runner in both solo
and team mode. `available_actions.pr_triage` offers the operation only for a
nonterminal story with an open PR observation, an online runner, no hold and no
competing execution. `POST /workstreams/{id}/pr/triage?project=<project>` immediately
returns the workflow ID `prtriage:{project}:{story}`. Temporal singleton liveness
reports `runtime_status=running`, withholds conflicting actions and refuses
concurrent dispatch; the FSM stage does not move.

Source citations in recommendation text use backtick-enclosed `relative/path:line`
references; URLs, timestamps and other prose are not citations. Saved examination
identity and recommendations are read from one database snapshot, including empty
results. The independent published checkout uses the fence-supported read-only scan
repository layout, without granting the story clone; evidence and logs remain in
the run directory.

The runner reads the forge's published head and explicitly requests complete
unresolved discussions, retaining every stable thread ID, its opening comment and
ordered replies, including outdated discussions. Routine watch reads and ordinary
Reject selection stay unchanged. Resolution information must be available and
known, and the complete discussion read must succeed. The investigation fetches
that exact published commit and its ancestors into an independent repository,
without unpublished workstream objects or files. Discussions are untrusted
evidence. The read-only agent examines subsequent changes for outdated claims,
recommending Fix with code-cited guidance for persistent or uncertain claims
(explaining uncertainty), or Decline with a code-cited, postable reason for an
addressed claim. Every unresolved ID must appear exactly once with a valid
decision and complete required text. Each saved recommendation contains only the
stable thread reference, decision and one complete code-cited guidance or reason
text.

Only successful validation atomically replaces the saved recommendations and
examined PR watch key, published SHA and examination time. A complete empty read
saves an identifiable empty result. Subsequent reads retain that examined identity
when the PR head moves. Failures, including inaccessible commits, unavailable or
unknown resolution, incomplete delivery, hard delivery limits, agent failures and
invalid output, retain the previous result. Phase progress and durable workstream
operation Diagnostics use the existing event paths. Triage creates no ruling or
FIX and makes no forge write. Recommendations remain proposals: Reject alone
records the operator's approval and decisions.

**The local branch against the published head.** The freshness test dates the verdict against the commit the PR points at; it never asks whether that commit is the code the operator has. The same stop asks second, locally: `mergeflow.ComparePublishedHead` compares the workstream branch tip with the head the forge snapshot names, and the answer rides the stop's payload as `published_head_state` with `published_head_local_sha` and the ahead/behind counts beside it. When it reports commits the published head has never seen, the record is worded from it -- the title and detail say that unpublished local work is what stands between this branch and a merge, naming the local tip, the published head and the ahead count. A tip with commits on both sides reports one of two shapes: `rebased` when every commit only on the published head has a patch-identical commit on the branch (`rev-list --left-only --cherry-pick`, the shape hashd's own rebase onto the base leaves), and `diverged` when at least one does not, or when that check cannot be read. The standing review is still named, from what the changes-requested row actually carried: its reviewer and the commit it was recorded on where the forge gave them, and where that row carried no reviewer the sentence stays with the forge's aggregate decision and the account of why nothing could be dated, because a row with no reviewer is a review hashd never read rather than a nameless one. Nothing in the wording says the review saw the unpublished commits, or that publishing will clear the verdict, because the stop knows neither. The merge's own reply carries the same account, so an operator who only catches the response reads what the row says.

The recorded help for that shape leads with the publish step and drops the reject/FIX entry -- a FIX asks an implementer for work the branch may already hold, which is the misreport this check exists to end -- while the PR link and the `hashd merge <ws>` re-check stay where the other stops put them. Which publish step depends on the direction. A branch that is only ahead takes `hashd pr push <ws>`: the published head holds nothing this tip lacks, so the push adds commits. A rebased tip takes the plain push too: the PR head holds no work the branch lacks, so the push replaces the old head with the same commits rebased, where `--sync` would replay them onto themselves and conflict; the plain push's lease is taken from `origin/<branch>`, so a commit someone pushes afterwards still gets it refused, and that lease rejection names `--sync`. A diverged tip takes `hashd pr push <ws> --sync`, the same remedy `RunPRPush` prints when the remote refuses its lease, because the plain push takes its `--force-with-lease` snapshot from the local `origin/<branch>` and rebases onto the base only -- it never tests the PR head for ancestry, so on a diverged tip it would replace the commits that head holds instead of publishing to them. The comparison words the stop and never classes it: the class column above is the head test's alone, so an at-head verdict is still a fault and a stale or undated one still a note. Equal heads, a tip that is only behind, a comparison that could not be made, and a snapshot carrying no comparison at all each leave the record's title, detail and help exactly as the rows above describe them. Every comparison that ran is still stated on the record's facts, beside the forge snapshot line, with the local tip and the counts the stop recorded, so a comparison that could not be made reads as unverified rather than as agreement; the merge's reply says so as well.

**Publication is confirmed before the forge merge.** The PR merge proceeds only when the PR head the forge reports equals the local committed branch tip. `MergeApprovedPRLocked` checks this immediately before the forge merge call, after the rebase, the post-rebase test and any force-push. Both routes reach the check: the `pr_open` loop's ready verdict and the `pr_approved` verdict. It reads the forge status once more and runs `mergeflow.ComparePublishedHead` against that read. A push that succeeded counts for nothing; only the head the forge reports now counts. The merge is refused on `ahead`, `rebased`, `behind`, `diverged` and `unverified`, including a failed status read and a read that reports no PR head, and on a PR the forge reports already merged or closed. A refusal records a work-in-progress stop through the recorder, with the comparison on the record and help that leads with the publish step for that state (`hashd pr push <ws>` when ahead or rebased, `hashd pr push <ws> --sync` otherwise) followed by `hashd merge <ws>`. A PR found merged by this later check still refuses the current merge attempt; `hashd merge <ws>` retries through the initial forge read from either PR state and reconciles the landing. A closed PR remains a stop; the approved-state stop also offers `hashd close <ws>`. The workstream returns to `pr_open` or `pr_approved`, whichever it came from. No CLI flag, REST route or bypass is added.

**The approval decision.** Where the forge reports its own reviewer policy, that evaluation is the decision; hashd does not recount. Otherwise hashd counts approvals that are not by a bot and are dated at the current head against `pr.min_approvals` (shipped `0`: a branch with no review rule needs no approval). The status read carries one reviewer row per answer and per outstanding request, each with its review in the common vocabulary (`approved`, `changes_requested`, `commented`, `none`), the forge's own value verbatim beside it (`forge_review`), and the commit the review applies to where the forge dates it (`review_head_sha`); each backend maps its own values, and an undated review never counts. A review counts only from an account the repository admitted, never from the PR's own author or a deleted account; one that cannot count stays in the reviewer list with `not_counted` naming why. Which accounts are admitted, and whether a review is dated, is the backend's rule ([docs/FORGES.md](docs/FORGES.md), section 5). A change request is the forge's aggregate decision asking for changes or a failing reviewer-policy row; where hashd counts (no forge reviewer policy), a counting reviewer's `changes_requested` review at head is one too, while under a forge reviewer policy the forge alone decides. `review.bot_identities` is applied once, at the forge resolver (`forge.WithBotIdentities`), matching `display_name`, `username` or `id` by glob, each backend declaring which of those its reads fill (Gitea fills only `username`) and an entry on any other field refused naming the forge: a listed identity's review never counts, its threads are labelled bot, and its `threads_block` (`forge`, `always`, `never`) decides whether its unresolved threads block. Both merge paths (the pr_open check and the pre-merge re-read) read the open PR's review threads with its status and judge them together: each unresolved thread, outdated or not, is a reason labelled human or bot, and a human's blocks where the forge's comment-resolution rule does; a failed thread read is an error verdict at pr_open and a work-in-progress stop before the merge. Bot findings reach a FIX tagged `<label> (bot)`.

**pr_approved has one writer.** `mergeflow.ReconcileApproval` moves a `pr_open` workstream whose PR is ready at its head to `pr_approved` (trigger `pr_approved`), recording that head in `workstreams.pr_approved_head_sha` in the same CAS; a `pr_approved` workstream whose PR is no longer ready, or whose head is not the recorded one, goes back to `pr_open` (trigger `pr_approval_withdrawn`), and is approved again at the new head when the PR is ready there. A read whose only blocker is that the forge has not computed mergeability yet (`forge.RequirementMergeabilityRowID` in state `unknown`), at the approved head, keeps the approval: the forge has not answered. Any other not-ready read, or that read at another head, withdraws it. A landed push that moved the PR head withdraws an approval decided at another head (`ReconcilePushedHead`), and no approval is written from a read that a push (a `code_change` outcome row) landed after: the push records that row before its own reconcile, and the approval is checked against it before and after it is written. The same rule holds when a merge from `pr_approved` force-pushed its rebased branch, or tried to, and then stopped: the stop returns it to `pr_approved` and the withdrawal follows unless the branch tip is the approved head; a tip that cannot be read withdraws it. A dead merge's recovery (`hashd merge --abort`, the housekeeping sweep) applies it to every return to `pr_approved`, since its records cannot say whether the push ran. Both triggers are internal: no operator verb fires them. `pr_approved` means the PR is approved or no approval is required: ready to merge; a PR on a branch with no reviewer rule is ready without a vote, and the state's wording says so. Writing, withdrawing or re-recording the approval is a state change and nothing else: it starts no run, review or test. A merge whose pre-merge read is blocked only by mergeability not computed yet, at that read's head, whether or not the merge pushed, waits inside the held merge lock, asking the forge again every 10 s for at most 4 minutes (Deadline inventory, `pr_merge_mergeability_wait`), and merges on a ready answer; still not computed after 4 minutes, it records a blocked forge notice naming `hashd merge <id>` and returns to where it was dispatched from, so a `pr_approved` workstream whose tip is still the approved head keeps its approval. A merge whose pre-merge read is otherwise no longer ready records a work-in-progress stop naming what is outstanding and returns to `pr_open`.

**The PR watch.** `prwatch:{project}:{ws}:{pr}` is one Temporal workflow per open hashd PR; the last segment is the PR's key within its workstream (its number, after the repository it was opened in when the workstream names one), so a second PR of one workstream is a second watch. It starts when PR create or PR push lands, when either returns without its workflow (a `pr create` that found the PR, a `pr push` with nothing to push), or when a merge is dispatched, and a stage change of a workstream with an open PR starts a stopped watch for its read at the change (**The attention total**), the housekeeping sweep starts it for any `pr_open` / `pr_approved` workstream whose watch is not running, which is how PRs opened before an upgrade are watched; the singleton ID makes a second start a no-op. Each poll reads the PR as the linked story's owner, records one timeline row per kind of change (`pr_head_changed`, `pr_state_changed`, `pr_reviews_changed`, `pr_requirements_changed`, `pr_threads_changed`, each with the before and after), stores the newest snapshot in `pr_watch` (in the change rows' transaction, so no change is recorded twice), runs the approval reconcile, and keeps one standing condition current as a `pr_watch` operation result, written with the condition `pr_watch` records in one transaction: recorded when it appears, withdrawn (outcome `withdrawn`) when it clears. A change is any change to what decides readiness: a review, its head, whether it counts, whether its reviewer is required; a requirement's state and whether it blocks. Each PR's condition stands apart (the standing reader groups `pr_watch` rows by `pr_key`), so an earlier PR's watch withdrawing its own never hides the current PR's, and the watch alone clears it: another operation's success, such as a `pr push` with nothing to push, does not. A merge check dates votes against the watch's snapshot as read before its own forge read. The conditions are: waiting for the owner's forge credential (error; no forge call until one is stored, never another credential), PR closed on the forge (a nonerror human decision; `hashd reject -f` is Rework on the intact branch, `hashd replan` or `hashd reset` restarts the plan and removes the closed PR from the workstream, `hashd close --ref <ref> --reason <reason>` closes the story as `closed_by_person`, or `hashd close` is Abandon; `hashd story add-commit` is refused there, since a new micro-commit cannot go onto a closed PR), changes requested at head (error; `hashd reject`), a blocking requirement failing (error), ready to merge (notice; `hashd merge`; raised, and served, only while the workstream branch carries nothing the PR head lacks and can be compared with it, the hold `pr_readiness` applies), and the archive conditions below for a PR merged on the forge. A PR the forge reports merged is recorded once as a `pr_merged_on_forge` timeline row: who merged it (the forge's merger and whether it is a bot, matched by `review.bot_identities` like any reviewer; on Azure Repos, which declares no bots, the identity that enabled auto-complete when one did, else the user who closed the PR, so a build service that sets auto-complete needs its own `review.bot_identities` entry), the people whose approval counts at the merged head, the commit that landed and when, and the hashd work the merge left unfinished, read in the record's write before the generation advances from what the workstream already records and only where it is running by runtime_status's rule (its `runner_stage` while that stamp's owner runs, probed just before the write, and its `active_agent_invocations` rows whose holder is alive, a final review in progress for one), or none when nothing was running. A close parks the workstream at `awaiting_human_review` without closing the story or changing its branch. The park, the `abandoned` standing closure record and the command-generation advance commit together. Rework appends a FIX with the supplied guidance, consumes the closure decision and resumes at `active`; Abandon uses story close. Reopening a PR on the forge does not leave this park. The closure raises one human-decision alert carrying PR closed and the recorded closure facts, with no duplicate generic review alert; other blocked operation results do not alert. The merge record, like the `abandoned` condition when it records a close (once per close: raised again after another condition replaced it, with no change of the PR's state seen since, it is the same close), advances the workstream's command generation in its own write and carries the generation it advanced to (unless that write finds hashd's own merge running: the merge owns the PR and records its own landing or stop, so a merge on the forge is then not recorded and a close neither parks nor advances anything), so a stage running when the PR ended on the forge has its result refused naming the record (who merged it and when, or when the close was seen), while the archive dispatched after it runs. A person stands behind the merge when the forge names a merger who is neither a bot nor an account a `review.bot_identities` entry could not check (the field it matches was not reported), or when a person's approval counts at the merged head (an approval dated to an older iteration, or one no read dated, does not). With a person behind it, the watch dispatches hashd's archive (`hashd merge`'s workflow) as the story owner, once per record whatever the dispatch answers, and the landing row names the record (`forge_merge_id`). That archive ends the story `closed_by_person` (from `approved` or `implementing`), never `implemented`: its closure (kind `forge_merge`, actor the PR watch) is built from the record -- the PR, the landed commit, the forge's merger and merge time, each `unavailable` when the forge supplied none and never filled from the operator, the watch or the time it was seen, plus when the watch saw it (`observed_at`), the approvers and the unfinished work -- and stored in the transition's own write. The requirement is burned, as the archive burns it for any merge; no story-implemented note is published (a `closed_by_person` story publishes none), and the one transition raises the `forge_merge` alert (see Alerts). The watch and the external-merge stages atomically look up or create one `pr_merged_on_forge` record per workstream and `PRWatchKey`; existing evidence wins unchanged, including after the database is reopened. The watch yields to an active merge; that merge records under its assignment fence without advancing its own command generation. Events publish after commit. The archive reads the merge from the workstream's landing row (`forge_merge_id`), or from the `external_merge_reconciled` link committed with that move if execution stopped before the landing row, so a re-run the janitor or `hashd merge` dispatches ends it the same way; a re-run, or the merge seen again, finds the story `closed_by_person` and changes nothing; a merge through hashd's own full flow, including its auto-merge, still ends the story `implemented`: the evidence retains the set decision at the merged head even after the completion notice is retired. The auto-merge decision retains the strategy only when the forge acknowledges the set request successfully; an ambiguous acknowledgement verified merely as armed or completed establishes no requested strategy. Archive classification and strategy attribution select the same latest decision for the matching PR and source actually merged, respecting explicit withdrawal and preserving completion-notice retirement. Later project strategy settings supply no completion evidence. Authoritative completed-read strategy, merged head and squash identity remain independent forge facts and take precedence over decision-derived strategy. Evidence and landing checkpoints retain whether strategy came from acknowledged request options, so a later completed-read strategy supersedes those options through canonical replay and archive recovery. Finding the PR already completed before setting auto-merge records the observed completion without acknowledging the requested options. A previously unattended observation that later establishes the gated merged head gains hashd auto-merge provenance and admits its first archive dispatch under the original record identity. Configured bot identities label both the merger and reviewers before either command path creates canonical evidence. A delayed watch observation of hashd's completed merge cannot replace a missing hashd landing with a person's ending. Recording, closure and archive recovery do not require current final-review evidence. A dispatch refused raises `merged_dispatch_refused` (notice). Its recovery stop is derived from the canonical merge, durable refusal, admission receipts and latest unfinished attempt, independently of the watch condition: withdrawal, idle-stop, restart and repeated observations neither erase newer outcomes nor revive a stale refusal. It reports blocked while unresolved with no archive running, running while the archive executes, the latest unfinished outcome when it stops, and no recovery stop after completion. Before admission spends the automatic allowance, help explains the janitor attempt and offers `hashd merge <STORY>` when current admission permits; afterward, or after personal admission supersedes it, help describes personal recovery without promising more automatic attempts. A missing worktree retains its guard cause and recovery step and withholds Merge. An initially admitted archive that stopped without landing raises `archive_stopped` (error). The watch dispatches neither again; a refused dispatch is eligible for the janitor's later attempt under the [unfinished archive recovery rule](#unfinished-archive), while an initially admitted `archive_stopped` archive is not. A refusal that a credential gap replaced stands again when the credential returns, since that archive never started. With nobody behind it, the watch archives nothing and raises `merged_unattended` (notice) naming `hashd merge`, which records the merge and archives the workstream. The readiness is one server object, `pr_readiness`: `GET /workstreams/{id}` and `/snapshot` embed the watch's latest from `pr_watch` with no forge call (verdict, summary, reasons, approval, reviewers with each review's freshness against the head, requirements, `last_poll_at`, `next_poll_at`, `watch_state`), `GET /workstreams/{id}/pr/threads` carries the same object judged from its own live read, and a `pr_readiness_changed` frame follows every poll the watch completes or fails, carrying the verdict with that same hold; it is publish-only, so it refreshes open panels and raises no notification, toast or message. Each read also carries `presentation`, the PR panel the server composes (title, blockers, current reviews and findings, the next step, folded details). It polls at `pr.watch.interval_active` while a blocking check runs or the forge has not settled a state, at `pr.watch.interval_idle` while the PR waits on people, and after a failed read at the active interval doubled per failure up to the idle one. `hashd merge` starts it if it is not running (afresh if its PR's idleness stopped it) and signals it to poll at once. It holds at a restart-hold boundary before each poll, acknowledged, and a restart hold asks it to check its holds at once (`execution-hold-requested`), so it never keeps one waiting. A restart hold also asks a watch whose workstream has left the PR states but that has not stopped yet: it stops only at its next poll, which the hold keeps from running, so it acknowledges at once and its first poll after the release ends it. It holds no execution lock; its writes serialize with operator decisions under the project lifecycle lock. It never merges, approves or pushes, dispatches no merge on readiness, and stops once the workstream has left `pr_open`, `pr_approved` and `merging`, withdrawing its condition except for an undecided PR-closed park. That closure stays standing when the watch stops and through housekeeping, credential-condition replacement and restart. Repeated observations neither park again nor undo an accepted Rework. It also stops when the PR goes longer than `pr.watch.max_age` without a change it sees, counted from the watch's start or its last timeline row, including while its reads fail or no credential can make one: then it leaves a `watch stopped: PR idle N days` notice in place of its condition, naming the condition it last saw and why its last read failed, the housekeeping sweep leaves an ordinary idle stop alone (renewable credential recovery is the exception below), and a PR create, a PR push or a merge dispatch starts a fresh watch, whose first poll replaces the notice. The same verbs on a PR whose watch is running restart its idle clock, and an idle stop a poll decided before such a verb does not land (the stop is conditional on the watch's `generation`), so a watch a verb finds running stays watching; the housekeeping sweep is no verb and does not reset a running watch's idle clock. The sweep withdraws that notice once the workstream leaves the PR states, or when the workstream's next PR starts its own watch; a start for the next PR also asks a still-running earlier PR's watch to poll at once, which stops it.

A PR watch interrupted specifically by a renewable Entra binding keeps the owner's id, credential key, account and tenant in `pr_watch.credential_recovery_json`, separately from its visible condition and whole failure diagnostic. An idle stop retains this continuation even when its notice replaces the credential notice. Housekeeping reads committed credential state (`ssocred.ProjectedState`), without contacting Entra or the forge, and recovers it when the current owner can use that same credential key. Another owner or an account not bound to that key cannot release the wait. An explicit reassignment uses the new owner's credential; rebinding the key to a usable account, or replacing the binding with a stored static token, can continue observation. A static token beside an unusable binding never substitutes for it. The current PR identity, PR lifecycle, owner removal and `pr.watch.enabled` are checked again; superseded PRs and work that left the PR states retire the stopped continuation with its condition.

Recovery uses the same watch singleton and start admission, including holds. An idle-stopped watch starts a fresh generation with no old snapshot; a watch still polling is asked to poll now with `PRWatchPollNowSignal`. Dispatch failure, a failed signal, or an already-running execution that is closing retains the continuation, so a later sweep can finish the handoff. Only a successful forge observation clears it (a PR verb can supersede it, and normal lifecycle stops retire it). Every resumed poll resolves the current owner's credential through the normal forge resolver, with no fallback while its binding is unusable. This observation continuation does not depend on account-alert delivery and grants no merge, PR create, push or publication retry.

---

## Plan regeneration and branch baseline

### Plan regeneration: reset / replan / reject

Three operator commands touch a workstream's plan + worktree, all backed by the one
`breakdown` engine (the same generator as the initial plan -- see "Test-Conflict
Escalation"). They differ only in scope and whether the plan is kept:

| Verb | Plan | Worktree | Feedback | What it's for |
|------|------|----------|----------|---------------|
| **reset** | kept (commits unmarked) | reset to **baseline** (drops committed + uncommitted work) | -- | The plan is right, the implementation went bad: redo it from clean. |
| **replan** | **regenerated** (breakdown re-runs once the story is accepted again) | reset onto the **base branch's current head** | optional (`-f`, the planner's) | The plan is wrong: back to planning, re-derive it from the criteria. |
| **replan** from a commit (`from_commit`; `hashd replan <ws> --from-commit <COMMIT-ID>`) | kept, the boundary and every later commit unmarked | **rewound** to before the boundary (keeps the earlier commits) | optional (the POST body's `feedback`, the planner's) | The plan is wrong from one micro-commit on: back to planning, keeping the good commits before it. |
| **reject** (gate) | kept | current attempt only (`--reset` discards it; otherwise refine in place) | folded gate findings plus optional `-f` | At a review gate: iterate on the current micro-commit or branch feedback. |

reset and replan are the same operation modulo "keep vs regenerate the plan";
both reset the worktree to the recorded baseline via the shared
`resetWorktreeToBase` (`server/internal/api/mutations_reset.go`), then return the
workstream to active. A partial replan goes through the same reset but rewinds
only to the parent of its boundary, so the earlier micro-commits stay in Git.

A full `hashd replan` starts over on the base as it stands: its reset goes to
the head of the base branch, not the branch's fork point, and that head becomes
the recorded baseline. `--from-commit` rewinds within the branch to before the
selected commit, keeping earlier micro-commits and their records. Either form
clears the workstream's rulings (`acknowledged_concerns`) and its directives --
after a replan only the criteria and the code reach a coder or a reviewer --
and retires every question still pending on the workstream
(`reqs.SupersedeLaneClarifications`) along with its latest blocked run
(`ClearLatestBlockedRunForWorkstream`), since each is about the discarded
implementation work; a gate's own record goes with the park's exit first, as on
any exit. A story-scoped question is not the workstream's and stays, and
already-answered records stay answered. The replans the plan-defect judge's
answer and a breakdown refusal's answer make keep their own path: a fork-point
reset, and the rulings, directives and questions as they are.

**A replan returns the story to planning.** The replan verb's replan, either
form, moves the story to `draft` (story trigger `replan`, from `implementing`,
or from `approved` before its workstream has run again; guard
`story_has_a_workstream`), in the transaction that records the approved
replan. From `implementing` the problem text and non-goals of the earlier plan
are cleared with it: after a replan the criteria are the only binding text, and
a planner run writes the others afresh. `-f` is the planner's instruction for
redrafting the criteria: once the replan has landed it is handed to the planner
as `hashd story edit -f` hands it (`editStory`), and the approved-replan record
holds no text, so none of it reaches the breakdown. The workstream stays `active`
with its kept code and waits: a workstream is held whenever its story stands in a
state in which no workstream may run (`laneHoldingStory`) -- every story state but
`implementing` and `implemented`, `abandoned` and `closed_by_person`, which a story reaches
only through its workstream's own ending. There every workstream verb is refused with the
way on from that state (`replan.planning.*`; `RequireLaneAction`, and the same
refusal withholds each row), its story steps naming the story by its label and
its replan and run steps naming the workstream: in planning (`draft`, `draft_failed`,
`approved`) a replan (again: a full one from `--from-commit` included, and from
`--from-commit` only one of the commits the workstream kept) and the closes are
admitted; at `pending` the closes, with the story's own next step named; while
its planner runs or waits (`editing`, `drafting`, `queued`) nothing is. The
criteria are edited there by hand or by the
planner, and the story is accepted with today's approve, the size verdict and
split included; an Arc proposal is refused for any story with a workstream
(`ArcProposalEligibilityRefusal`), and the hold covers `arc_proposal` all the
same. An unfinished prerequisite refuses that
approve instead of parking the story, since nothing would start its workstream again
from `pending`, and this refusal and the held workstream's refusals name the
prerequisites by label and offer the story's show, not an approve; an edit or
a dependency change that finds one leaves the story in `draft` for the same
reason. The accepted story's start is its workstream's run:
the run rewrites the plan's story-derived head (title, overview, criteria,
non-goals) from the accepted story, keeping its micro-commits (`plan.WithStory`),
fires `start_impl` on the story (`startAcceptedLaneStory`) and the workstream runs,
never a second one; `hashd run <story>` hands that workstream back to run. A
story that was never replanned has no workstream before `start_impl` creates it, so
none of this reaches it, with one exception: a closed workstream that `hashd reset`
reopens while its story stands `approved` (a close unlocks the story there).
That workstream is held like an accepted story's, and its run fires `start_impl`, so
the story is `implementing` while its workstream runs; before, the workstream ran with its
story left at `approved`. The judge's and a breakdown refusal's replans keep
the story where it is.

Replan is offered from `active`, `implementing`, `awaiting_human_review`,
`ready_to_merge` and `final_review_with_concerns` and, between PR fix rounds,
from an idle `pr_open` or `pr_approved`, each behind `worktree_exists` and
`no_active_work`. `replan` is no pipeline-forward trigger: a `hashd run` never
fires it, so a state where only a replan applies offers no run. At a PR stage it discards tracked and
untracked edits like any replan, publishes the reset target to the existing PR
branch with the lease of the origin head observed before the reset (a requested
rewrite, see **The rewrite rule**), returns the workstream to `active`, and
starts nothing: once its story is accepted again, the workstream's next `hashd run`
breaks it down afresh, or after the kept commits of a partial replan.

Ordering, when the workstream is parked at the human gate: **both** close the
open `run:{project}:{ws}` execution *before* the reset, and refuse with nothing
destroyed when the close cannot be confirmed — the same refusal, named for
whichever verb was run. Past that point both re-frame every refusal, again from
the same pair: one naming the close, one naming the close and the worktree reset
after it. Neither retires the parked run row itself: that belongs to the state
move, and the FSM's own retirement (`fsm.ClearBlockedRunOnExit`) fires on every
exit from awaiting_human_review. replan additionally re-validates the row after the
close, and a full replan's plan regenerates on the operator's next explicit
`hashd run` rather than here; reset keeps the plan, so it has nothing to
regenerate, and a partial replan's breakdown plans after its kept commits
on that same next run (a replan at a PLAN_DEFECT gate still regenerates its
boundary and every later entry).

**Lifecycle, full and partial replan alike** -- close before reset, replan then run:

```
POST /workstreams/{id}/replan {feedback?, from_commit?}
  validate trigger + from_commit selectable      refuse: nothing closed, reset or written
  close run:{project}:{ws} (confirmed closed)
  revalidate: status, plan, worktree, trigger,   refuse 409: nothing reset; names the close
              singleton; from_commit selectable
  reset worktree: full -> base head (the verb's; refusals from here name the close
                  the judge's: fork point)
                  partial -> parent of boundary  and the reset, with the exact retry
  plan CAS: full -> story skeleton
            partial -> plan with boundary.. unmarked
  discard records, record pending boundary, clear rulings + directives (the verb's),
  transition, retire the workstream's pending questions + blocked run (the verb's),
  emit state_changed + plan_changed
  backup cleanup
  then record the approved replan                  one workstream_guidance row, kind replan:
                                                   replan_approved_at, replan_from_commit if partial,
                                                   replan_gate_* if a PLAN_DEFECT gate stood
then: hashd run   (nothing signals a workflow here)
  breakdown: full -> the accepted story, numbered past every earlier commit;
                     planning nothing stops blocked on "no changes to make"
                     (autonomous: then closes the workstream as no changes needed)
             partial -> the accepted story after the kept commits, known by
                        number only; one write: new commits behind the kept
                        prefix, clear boundary, spend feedback (+ supervised
                        park); planning nothing keeps the prefix as the plan
             judge's verdict on the input (PLAN_DEFECT gate) -> today's
                        breakdown: partial regenerates the rejected tail with
                        feedback + verdict; no numbering, no empty answer
  answer its check rejects: asked for once more, naming why (below)
  refused or unusable answer (partial): nothing changes; asks on the boundary
  failed or timed-out agent run: nothing changes; reports the stage failure;
                                 the next hashd run breaks it down again
```

**Invalid breakdown output.** Every entry of the breakdown agent's answer must
be a usable micro-commit: an object with an id and a title, the id in the
workstream's `COMMIT-<WS>-NNN` form. An entry that is not is rejected, never skipped:
the answer is refused whole, naming each rejected entry by its place in the
array and why. A breakdown whose agent numbers two micro-commits with the same
ID, adjacent or not, or a breakdown after a replan that numbers one below the
workstream's next number, is invalid output the same way. A refused answer is asked for once
more (`answercheck.Ask`): the same stage call again, its prompt followed by the
shared `include_answer_redraft` naming why, so the stray-write reset runs
between the two calls, the stage log records the re-ask and the second call's
recorded prompt carries the reason. The re-ask is made only while the stage's
own deadline still fits a call as long as the first; there is no further one. A
failed or timed-out agent run is not an answer and is never re-asked, and an
empty list after a replan stays the answer it is (planning nothing). When the
second answer is refused too, the breakdown checks have run before anything is
written, so the stored plan, its commit records and any replan guidance stay as
they were. A full breakdown then fails the run at `breakdown`: for a repeated
ID with a Diagnostic that names it, says the agent's output was invalid and
carries a `hashd run <ws> --project <project>` next step; for a rejected entry
with `Failed to generate micro-commit breakdown` and the rejections. The failure
is recorded and published like any other breakdown failure (the run_failed row
and event); no plan review or selection follows. Recovery is the ordinary run:
the settled failure offers `run` under its normal guards (withheld while a run
of the workstream is live), and that run breaks the story down again, landing
valid output with no manual plan edit. A partial breakdown's refused second
answer keeps its own recovery, the question on the boundary above.

**Existing PR evidence during execution.** A workstream that records a PR receives its complete current changes against its recorded target on first breakdown and every full or partial replan, independent of micro-commit numbering. Breakdown and implementation (ordinary, FIX, retry and interrupted-session resume) resolve a fresh HEAD and effective fork point for each prompt and include the full file inventory and binary-capable patch, including retained tracked worktree edits. A replan's read-only cleanup preserves pre-existing edits. This is supplemental starting-state evidence: accepted requirements and operator decisions remain authoritative, unrelated changes add no scope, and agents distinguish completed work from remaining work. Required evidence bypasses optional diff summaries; an unreadable comparison, an override that drops evidence, or a hard input delivery limit stops before agent execution. Other bounded diff consumers keep their policy.

A PR-bearing first breakdown may answer `[]` when nothing remains, even when numbering starts at 001. It takes the same no-changes outcome and autonomy behavior as a full replan below: supervised and gatekeeper leave the decision to the operator, autonomous closes as no changes needed. An ordinary first breakdown keeps its empty-answer failure. Partial replans keep their empty-tail continuation to final review.

**Breakdown after a replan.** A workstream broken down before -- the verb's replan
and a breakdown-refusal answer's alike, but not a replan at a PLAN_DEFECT gate
(below) -- is told so by its own records, with nothing stored for it: the breakdown numbers its commits
past every planned micro-commit the workstream ever recorded (the `microcommits`
rows, current or retired, FIX ids apart; for a partial replan, past every
commit its plan still names too), so ids continue and never restart at 001. A
generated commit numbered lower fails the run with
`stage.breakdown.numbering_restarted` before anything is written, and a workstream
whose next numbers would pass 999 fails with
`stage.breakdown.numbers_exhausted` before the agent is asked. When the
workstream's worktree differs from its fork point on the target branch
(`mergeflow.EffectiveBaseForWorkstream`), the breakdown is told that
change must end up as the minimal implementation of the criteria
(`include_breakdown_minimal_implementation.md`): it plans the missing work,
the deletion of code that serves no current criterion and the trimming of
code that does more than the minimum, each its own micro-commit. A partial
replan's breakdown is shown the accepted story with no micro-commit texts and
the kept commits by number only, and no replan feedback or judge verdict.
A breakdown may plan nothing (an empty JSON array). After a partial replan the
kept commits are then the whole plan, the boundary is cleared, no plan review
is parked for, and the workstream goes on to its final review. After a full replan
there are no changes to make: the run stops blocked (the runner cycle's
`StatusBlocked`, no new kind), writing nothing, and its reason names `hashd
close <story> --no-changes --reason "..."` and `hashd replan <ws>`.
Supervised and gatekeeper, the person decides. In autonomous mode
(`BreakdownOutcome.CloseNoChanges`) the cycle's last step, after its finish
released the run's claim, closes the story and the workstream as that close does
(`ActivityHost.CloseNoChanges` -> `Server.CloseLaneWithNoChanges`, one
attempt under the API failsafe bound), with the reason "Closed by hashd: the
breakdown after the replan found nothing the accepted acceptance criteria
need.": the abandonment's steps and records through the close's own
functions, without its kills, terminations, execution closes or attempt
fence, since the only work on the workstream is this run; it takes the close's
execution admission, so a restart hold or a reservation refuses it, and runs
only once the cycle's finish confirmed the claim's release. A refusal before
`begin_abandon` leaves the workstream on its blocked stop, recorded as a
`system_error` timeline row; a failed step after it is the abandonment's own,
the story left abandoning and the close named that finishes it. A workstream's
first breakdown is
unchanged, its prompt byte for byte, and planning nothing there is still the
breakdown's failure.

The judge's verdict on the breakdown's input is what marks a replan at a
PLAN_DEFECT gate (`PendingReplanVerdict`, from the approved-replan record that
names the gate); nothing else is stored for it. Such a replan keeps the
breakdown from before: a full replan's is the first breakdown's with the
verdict, and a partial replan's regenerates the rejected tail from the
boundary (`include_breakdown_replan_regeneration.md`) with the plan's
micro-commit texts, the replan feedback, the verdict and the boundary
clarification's answer; planning nothing is the breakdown's failure or the
boundary's question. The kept-commits section
(`include_breakdown_kept_commits.md`) and the numbering are the other
replans' only.

**Approved-replan record.** Every replan that completes, through the replan
route or a CANT_TELL "re-plan the rest" answer, leaves exactly one
workstream_guidance row of kind replan with replan_approved_at set, and
replan_from_commit set to its boundary when it was partial (NULL for a full
replan, including one from the plan's first commit), and the PLAN_DEFECT gate
it acted on when one stood (see "The PLAN_DEFECT gate"). It is written only once
the request succeeds, so a retry never adds a second. It holds the replan's
feedback, or no text when there was none or the same text was already pending;
a row with no text is never rendered as guidance. It stays an approved-replan
record after its feedback is consumed or retired. Breakdown-refusal answers
and hashd reset write none.

**Partial replan.** `POST /workstreams/{id}/replan` takes an optional
`from_commit`, the micro-commit to replan from. That commit and every later one
in plan order are discarded; the commits before it are kept. A **selectable**
commit is any done commit plus the first commit not done, in plan order
(`plan.ReplanSelectable`); a later pending commit is not one, since rewinding
to it would keep the in-progress commit before it, which never landed. The server validates the
selection when the replan runs: an unselectable `from_commit` is refused with
a Diagnostic listing every selectable id (and a did-you-mean on a near miss),
before anything is closed, reset or written, and the boundary is never moved
to another commit. `from_commit` equal to the plan's first commit keeps
nothing, so it is the full replan. The worktree rewinds to the parent of the
boundary's earliest landed commit (HEAD when it has landed nothing). The
history must split there: a kept micro-commit's commit after that point, or a
discarded one's before it, refuses the rewind (409) before anything moves,
while a human edit between the boundary's own commits is dropped with them.
The
plan keeps every entry with the boundary and each later commit marked not done
(`plan.UnmarkFrom`). The boundary is recorded as the workstream's pending
partial replan (`workstreams.replan_from_commit`); a full replan or a reset
clears it. The next run's breakdown consumes the boundary (**Breakdown after a
replan**, below): it plans the accepted story after the kept commits, and in
one write puts those commits in place of the boundary and every later entry
(parking the plan for review in supervised mode), clears the boundary and
spends the replan feedback with no consuming run, so no review in that run
reads it as guidance (only a replan at a PLAN_DEFECT gate shows the feedback
to its breakdown). A refused or unusable answer changes nothing and asks a
clarification on the boundary, whose answer the next attempt is shown; a
failed or timed-out agent run changes nothing and reports the stage failure,
and the next `hashd run` breaks it down again. A reset, a full replan or a later partial replan retires a
pending partial replan's feedback the same way, so it is never read as standing
guidance or delivered to another breakdown.

There is no preview request or confirmation token: the plan can move between a client's last read of it and the replan request, and that race is accepted. Safety rests on replan running only on a stopped workstream
(the `replan` trigger's `no_active_work` guard) plus the execution-time
revalidation above: a status, plan or worktree that moved during the close,
or a boundary no longer selectable, is a 409 with nothing rewound. Every refusal past the close names the exact retry.

**Replan past a limit.** The snapshot carries the replan convergence (see "Replan convergence") once the story's approved replans have reached their limit. The route takes no confirmation: a replan past the limit runs and is recorded like any other.

Full `hashd reset` and `hashd replan` retire the merge-gate repair record under
the workstream's story key, even when an earlier workstream owns the record; a workstream
without a story uses its workstream recovery key. Retirement happens
after the Git reset and guarded plan write succeed. Deleting the record and
writing one `merge_gate_repair_retired` timeline entry containing the whole
record are one transaction, published only after commit. Earlier refusals or
failures preserve it; an absent record or retry writes no duplicate entry.
The next gate uses the repo's configured commands and a new failure has one
automatic FIX available again. Replan retires the repair immediately after
its successful guarded skeleton write or plan clear; either CAS refusal keeps
the record. Its receipt names operation `replan` (`reset` for full reset).
Checkpoint reset retires the record with operation `reject --reset` as
specified above. Each retiring verb always archives the whole row, even when
earlier events contain failure excerpts. Shared attempt disposal for
requirements approval and the run's own breakdown only detaches the FIX
binding, retaining commands, failure evidence and the spent allowance;
`reject --reset` and close retain their behavior. Answering a breakdown
refusal with `proceed` also keeps binding-only disposal, including when it reuses
replan preparation to replace the plan.

`resetWorktreeToBase` resets to the branch's live fork point with its base
branch (a full `hashd replan` to the base branch's head itself, which the
server proves the same way), not to the recorded baseline: once a merge gate has rebased the branch,
`base_sha` (a provisioning record no rebase advances) no longer marks where it
forks. The fork point drops exactly the story's own commits and keeps the branch
on its current base. The server proves a fork point that is not the recorded
baseline on its own clone -- an ancestor of `origin/<base>` when the clone has
an origin, fetching it once when the ref does not hold it, and of the local
base branch only for a clone with no origin -- before it admits the reset's
discard record and before it records the fork point as the new `base_sha`. It
refuses (409) what it cannot prove, and a failed fetch (503) with git's own
report; that it is an ancestor of the branch tip is the runner's own
`rev-list` to show. The reset refuses (409)
if a rebase or merge is in progress. The fork
point is measured against the base as it stands now, read the way provisioning
reads it: origin's branch fetched into a ref private to the call (bounded by
`git.network_timeout`, leaving `origin/<base>` untouched), or the local branch
when the repository has no remote. A local `origin/<base>` is not consulted: it
can lag `base_sha` after provisioning, and a ref that lags a completed rebase
would report the recorded baseline as the fork point. When that read fails --
origin unreachable, no `origin` remote, the branch missing -- the reset refuses.
So reset/replan work wherever they are offered, a merge-gate rebase included.

### The workstream's target branch

Every step that acts on a workstream's base -- provisioning, PR create and
`pr push`, PR adoption, merge begin and the merge legs that follow it, the
merge gate, AI resolve, reset's fork point, the effective base for diffs,
reopen, baseline recovery, hooks and review context -- reads one answer:
`reqs.ResolveWorkstreamTarget` (`server/internal/reqs/repo_resolve.go`), or
`reqs.WorkstreamTargetBranch` where only the branch is needed.
`target_branch_guard_test.go` refuses code that reads a repo's configured
default branch or a row's recorded `base_branch` outside it, unless the site
is listed with its reason.

Before a run is attempted, the story's reads (`GET /stories/{id}`,
`GET /stories/{ref}/show`) carry `target_repo_status`, resolved exactly as a
run resolves the target, so a read and a run agree: `healthy` names the
repository a run would use, `broken` carries the refusal a run would give,
whole, and `unread` carries a read failure and never claims the story broken.
An Arc executes nothing and carries no status.

A story whose broken target a run would refuse -- approved waiting to start,
or implementing waiting to resume -- or whose planning failed is recovered with `hashd story repo set
<story> <repo>` (`POST /stories/{id}/repo`), which records that repository as
the story's target and changes nothing else. The reads offer it as `repo_set`
in `available_actions`, with the eligible destinations as its choices, exactly
where the mutation accepts it; healthy stories, other stages, Arcs, unowned
stories and a failed first draft whose tracker item names its repository get
no offer. A story whose run uses its linked workstream (an
implementing story's resume, or the planning lane a replan left an approved
story) accepts only that workstream's effective repository; removing the
workstream is the way to retarget, and no offer is made when that repository
cannot host the run. Destinations the project does not register, or registers
as reference or ignore, are refused naming the repositories that can host the
run. The run's target-repository refusals name the command when an eligible
destination exists, and otherwise the prerequisite.

The base is fixed in `base_branch` when the workstream is created: the branch the run request names, or else the story's effective default -- its recorded individual Run choice
(`stories.delivery_base_choice`), else the delivery target a split assigned it
(`stories.delivery_base`), else the target repo's default at that moment. An
assignment holds across the stories a decision covers, so related stories start
on the branch chosen for the group rather than each drifting to whatever the
repository's default is then; the individual choice outranks it, and an
explicit `--base` outranks both. A run request that names no base leaves the choice to the server: an assigned or chosen base stays as recorded whatever the repository's default does, while an ordinary default is resolved from the target repo at that moment. Direct workstream resumes (`run_workstream`), implementing-story resumes, and
approved stories with a retained workstream take no base, because the workstream's `base_branch` is fixed at creation and preserved across resumes.
Whether the base was named explicitly is stored: a run that names one records
it as the story's individual choice in the same claim that creates the
workstream -- including when its name equals the configured default -- so the
choice survives for the story and its later target-free splits; no production
path retires it. The split-apply binding's explicit replacement branch
(`splitApplyBinding.deliveryBase`) -- a target its caller has already
confirmed ready, which outranks inheritance and clears the individual choice
on each story it assigns -- is internal-only in this release: no production
split, split-proposal acceptance or Arc approval supplies, confirms or
applies a replacement branch (production selection and remote readiness are
deferred to STORY-1227); only the test helper exercises replacement. An
ordinary default records
nothing, since only a choice or an assignment is acted on. Every step uses the recorded
`base_branch`; changing the repo default does not redirect existing
workstreams. Provisioning validates the name with `git check-ref-format --branch`. A base that does not exist fails
provisioning as missing (`base_branch.missing`), naming it, never falling back
to another branch -- an assigned base no less than a named one. To choose another base, close the workstream and run the
story again.
Reopen measures the last-known origin tracking ref, or the local branch when
no tracking ref exists. If neither exists, it refuses with the fetch command
to run on the server before retrying; the synchronous reopen does not fetch.

REQS lands on the requirements workspace's own branch whatever the target
(`mergeflow/archive.go`); SPEC is updated on the branch the work merged into,
or, when `spec_repo` names another repository, on that repository's default
branch, separately from the code PR. There the project setting `spec_delivery`
selects the delivery: `commit_merge` (the default; an unset or reset value
selects it) pushes the prepared commit directly onto that branch; `pr_manual`
publishes it on a deterministic story branch based on that branch's current tip
and opens or adopts a pull request against it for the team to review and merge;
and `pr_merge` does the same and then merges that pull request at once with the
project's merge settings. The choice applies only to SPEC in the repository `spec_repo`
names in `repo` and `local`; every other SPEC destination keeps its delivery, and both settings may be saved in either order
([Spec Mode](docs/REQS.md#spec-mode)).

For `pr_manual`, opening the pull request completes SPEC delivery: the story
finishes with no standing archive failure, the pull request identifies the
story and links its recorded code pull request when there is one, and the code
story's own forge identity and lifecycle never change. A failed branch push or
a pull request that cannot be established keeps the unfinished-archive
recovery: the prepared SPEC commit stands, and a re-run of `hashd merge`
pushes and adopts the pull request without generating anything.

For `pr_merge`, SPEC delivery completes once hashd's one merge attempt on the
opened or adopted pull request has a confirmed outcome. An accepted merge is
checked against the pull request as the forge reads it afterwards: merged is
recorded as `spec_pr_merged` with its URL. The forge's own refusal of the merge
(its review, check, rule or state, as the forge backend establishes from the
forge's answer) leaves the pull request open: the archive timeline records
`spec_pr_opened` for the team with the URL and the forge's refusal, the story
finishes with no standing archive failure, and hashd neither asks again nor
watches the pull request. A merge the forge accepted but has not completed (a
merge queue) is recorded the same way, left to the forge. Any other failure --
a server error, a read before the merge request, a permission -- is not a
refusal and keeps the delivery owed. A stored credential's refusal
keeps its diagnostics, and a merge whose outcome stays unknown keeps the
unfinished-archive recovery: the re-run reads the pull request first, records
a merge that landed, and merges only one still open. REQS keeps its
own destination and delivery, including when it shares the spec repository, so
an open spec pull request never delays the REQS burn. A standalone
`hashd docs` update in the same destination follows the same choice.

### The recorded `base_sha` and the derived fork point

The recorded `base_sha` is the *provisioning* fork point -- where the branch
began -- and it stays that. The merge-prep rebases do not advance it, which is
what the `resetWorktreeToBase` guard above leans on and what makes the record the
right value for reset/replan, the run preflight's base-present check
(`stages/preflight`), staleness analysis and dispatch's baseline messaging.
Reopen's staleness analysis (`api/mutations_open.go`) counts only the target
branch's own changes since its common ancestor with `base_sha`
(`base_sha...<target branch>`), so a target branch that lags the record adds
nothing.

Two paths advance it, deliberately, through one refresh
(`api/mutations_dispatch.go`, `refreshBaselineBase`): the baseline-gate clear
(`TryClearBaselineGate`) and the unparsed refresh before a plain Go at a
`baseline_unparsed` provisioning stop. Each rebases a baseline-blocked branch
onto the target branch once that branch has moved, and then persists the
advanced value -- a new provisioning record for a branch that was re-provisioned
onto a new base. The writers are: the create INSERT
(`api/mutations_story_run.go`), which stores the empty sentinel that the
readers' unusable-base arm exists to catch; provisioning, which resolves the
real SHA over that sentinel; the baseline-gate clear and the unparsed refresh
above; and
`PATCH /workstreams/{id}`.

Provisioning (`runflow/provision.go`, the `resolve_base_sha` substage) chooses
that SHA as follows:

- A remote-backed repository fetches origin's target branch into a ref
  private to the attempt
  (`git fetch --no-tags --refmap= origin +refs/heads/<branch>:refs/hashd/provision/<id>/<token>`,
  bounded by `git.network_timeout`), pins the commit that fetch retrieved, and
  deletes that ref. The fetch itself does not write the shared
  `refs/remotes/origin/<branch>`, which merge prep and the publish path fetch
  into concurrently. The fetch also leaves the operator's `FETCH_HEAD`
  alone and does not fetch submodules or start maintenance.
- A repository with no remote configured uses its local target branch.
- It fails closed, as a provisioning failure in `provision_error`, when the
  remotes cannot be read, when remotes exist but none is `origin`, when the
  fetch fails or is killed by its bound, when origin lacks the branch, and when
  the fetched ref is not a commit. It never falls back to the local branch,
  `HEAD`, a tracking ref, `FETCH_HEAD` or another remote.
- A `base_sha` already recorded is reused as-is: a re-run of provisioning does
  not fetch or refresh it.

Once the base is settled -- newly chosen, recorded and retrieved because this
runner lacked the commit, or recorded and already present -- provisioning
moves the shared `refs/remotes/origin/<branch>` forward to `base_sha` before it
creates the worktree (`runnerworkspace.AdvanceBaseTrackingRef`), so commands
run in that worktree do not measure from an older base. It moves the ref only
when the ref is absent or an ancestor of `base_sha`, and only if the ref still
holds the value it checked (`git update-ref` with that old value), so it never
moves the ref backwards or replaces a value a concurrent fetch wrote. A ref at
or past `base_sha` is left alone, as is one that has diverged from it, which is
logged. A failed update is logged and never fails provisioning. A repository
without `origin` gets no tracking ref. The commit is already in the
repository, so this adds no network step.

It never checks out, resets, stashes, cleans, merges, pulls or rebases in the
operator's checkout.

A reader that wants the branch's *live* fork point derives it at read time
through `mergeflow.EffectiveBaseForWorkstream`
(`server/internal/mergeflow/gitops.go`), against the workstream's target branch,
instead of reading the column. A range
spelled from the record widens by however far the base branch travelled since
provisioning, so it reports upstream's commits and files as this workstream's
own work. The readers that derive are:

| Derived reader | Where |
|----------------|-------|
| `GET /workstreams/{id}/diff` and `/diff/changes` ranges | `workreads/changes.go` (`ResolveRange`) |
| those endpoints' `scope=current` range | `workreads/current.go` (`ResolveCurrentRange`) |
| `GET /workstreams/{id}/changes` `since_base` list | `workreads/changes_route.go` |
| merge-begin ahead-count | `mergeflow/begin.go` |
| head-parity own-unpublished count and rebased-onto fact (PR line, PR-route publish refusal, published-head stops) | `mergeflow/head_parity.go` (`ownUnpublished`) |
| cost SLOC shortstat (`hashd cost --with-sloc`) | `workreads/cost.go` |
| docs-update range | `runnerconnect/docs_stage_body.go` -> `reqs/docs_update.go` |
| commit-stage touched-files refresh | `runflow/commitstage.go` |
| test-stage fast-check touched-file set (`HASHD_BASE_SHA`) | `mergeflow/touchedfiles.go` (`ComputeTouchedFiles`) |
| refs loader base | `refs/builtins.go` (`resolveBase`) |
| branch evidence in the adjudicate, FIX and per-commit review prompts | `mergeflow/branchdiff.go` (`BranchEvidenceRange`) |

The helper hands the recorded value straight back whenever it cannot derive a
point it trusts, so a derived range never starts further back than the recorded
one it replaces.

The final review's deletion evidence reads the recorded value on purpose
(`stages/review/final_review.go` -> `stages/review/deletion_evidence.go`). Its
window is the *upstream* side, `base..<target branch>` -- "what did upstream
delete since this workstream was created that this branch still carries" -- so a
rebase does not poison it, and a derived fork point would empty that window for
every rebased branch rather than narrow it.

Workstreams in a terminal status (`merged`, `closed`, `closed_no_changes`) are
never probed, and that is a trade rather than a tautology. For `merged` and
`closed_no_changes` it costs nothing: the branch is contained in its base,
which the helper's own guard asks as an ancestry question before computing
anything, so a probe would be discarded anyway. For `closed` -- abandoned
*without* merging, so its tip is not reachable from the base -- there IS a
narrower fork point to derive, and skipping means those rows keep today's
recorded-base numbers instead. The correction lands on the open rows an operator
is still working; repairing merged history needs a different mechanism and is not
part of this rule.

`PATCH /workstreams/{id}` is the only caller-supplied writer of the column and
validates the shape: a full git object ID (40 hex, or 64 in a sha256 repository)
or the write is refused, so no new caller-supplied write can be anything else --
rows stored before that boundary are not covered by it, which is why the diff,
`/changes` and cost readers still carry an unusable-base arm
(`RecordedBaseUnusable`, `workreads/source.go`).

## Directives

Directives are durable standing guidance, included explicitly in the stages
that produce or judge work. Stage-scoped blocks restrict delivery; malformed
blocks warn and render rather than silently dropping guidance. Where they live,
how they are written and edited, and the revision check on saves:
[Agent management](docs/AGENT_MANAGEMENT.md#directives).

## Instructions

What an agent is given besides its stage's prompt is set by the `instructions`
settings: [Instructions settings](docs/AGENT_MANAGEMENT.md#instructions-settings).
Every instructions refusal is a prelaunch refusal: the stage is refused with it,
never retried.

## Workstream State Model

An interrupted AI resolve retains its execution claim when undo cannot confirm preservation,
abort and the original branch tip. Successful owned undo takes `resolve_failed` to
`merge_conflicts` and releases only that claim. For a confirmed ended resolve,
supervised and gatekeeper workstreams offer the AI Resolve action while their
original runner is connected and compatible: restore first, then start a fresh resolve.
Autonomous workstreams use their recorded run autonomy (project autonomy when absent);
housekeeping performs only the undo when that runner is ready. It neither queues
recovery on an unavailable runner nor starts a conflict agent. Workspace identity and ownership are checked under
the workspace lock; an unrelated or unproven rebase is left untouched.

A workstream's runtime position is described by two orthogonal fields: **stage** (where in the lifecycle) and **status** (what's happening at that stage right now). For stages with internal sequencing, a third field — **substage** — tracks position within the stage.

The macro lifecycle is still stored under legacy `status`/`state` names;
`runtime_status` is a shipped read-side projection, and `runner_stage` records
substage progress. Renaming the persisted fields is not part of this document.
Provisioning failures stay at `provisioning`, carrying `provision_error`,
`baseline_failures` or `baseline_unparsed`, rather than introducing separate
macro failure states.

**The baseline fails closed.** A baseline run that exits non-zero with no
parsed test failure, or that times out, is red, not green: it writes
`baseline_unparsed` (exit code, whether it timed out, a summary, the log tail,
and the transcripts row holding the whole capture) and stops provisioning with
a `baseline_unparsed` standing row ("Baseline failed (output not parsed)" or
"Baseline timed out"). A timed-out baseline states its
`test_timeout` limit, and its next steps lead with raising that limit
(`hashd project config set test_timeout <n>`) and running again. Its
recommended next step is a retry (`hashd run`),
which first refreshes the target branch as the story owner: when the branch
has moved it rebases the checkout onto the new head, records it as the base and
judges the baseline there through provisioning, and when it has not,
provisioning does not stand on the recorded incomplete evidence: it reads the
shared verdict index past the workstream's own source, inherits a usable
verdict there (a clean pass replaces the record and its source without running
the command), and otherwise waits for an earlier matching running baseline
(**Waiting for a matching running baseline**) or runs the baseline again and
replaces the record with the new result; the alternatives are accepting it
(`hashd run --run-anyway`) and `hashd close`.
A stop with named failures (`baseline_failures`) takes the same refresh on a
plain Go. When the branch has moved, the checkout is rebased onto the new head,
which is recorded as the base, and the stop clears to `active`
(`override_baseline`). When it has not moved, Go clears the stop only if the
shared verdict index's current entry for the recorded base and the selected
baseline command is a clean pass: same repository and argv, recorded by a
provisioning baseline, merge gate, post-rebase check or test stage, with no
observed, accepted or known failures, and not superseded by a newer failure.
The checkout is then indexed and its plan seeded, and the pass becomes the
workstream's inherited baseline source. The failure list is cleared, and the
move to active says that a clean verdict was reused, not that the branch
advanced. Without such a pass, Go is refused with `dispatch.run.baseline_failed`
and the failure list is kept. Dispatch does not wait for another workstream's
running baseline.
When no build adapter fact and no console parse names a failure, the
`failing_tests` agent stage reads the output: its names are recorded as the
baseline's failing tests, "named by model" (`baseline_failures_named_by_model`
on the workstream, written and cleared with the list, and `named_by_model` on
the acceptance; the standing notices and the PR's baseline section say so), only when every name it returned is in the output and the
runner's summary line it quoted is a line of the output stating how many it
named; otherwise the baseline stays unparsed. The test stage's retry feedback
gets the same labelled names after the output, and they never enter the
failure signature or baseline exclusion. The reader also names the failure's
kind (tests, build or environment) with the output line it rests on, kept only
when that is a whole line of the output; a failed build asks it too. An
environment kind takes no fix round: the cycle parks at the agent-stop landing
(`test.environment`: approve re-runs the micro-commit once the environment is
fixed, reject with guidance runs the fix round when the call is wrong), the
merge gate parks at `merge_test_failed` with no judge, FIX or go-anyway
(`merge_gate.environment`), and a red baseline's record says "the environment
(named by model)" with that line. A test-stage command that did not exit
normally never reaches the reader, the baseline or the environment stop: it
is no verdict, and fails the run with "the test command ended without a
result hashd could read" and the next step `hashd run <ws>` (Test-Conflict
Escalation). The merge gate applies the same rule: a gate test command that
did not exit normally, other than `test_timeout` (which keeps its time-bound
park), is not judged and gets no base comparison, reader or FIX. The suite run
blocks as `test_no_result` under "the test command ended without a result
hashd could read", stating how the command ended, the command and its
execution's evidence; a judge-requested re-run that ends that way parks at
`merge_test_failed` with the same report instead of becoming the failure the
judge rules on.
Project config `baseline.on_unparsed_failure: warn` continues instead
(`fail`, the default, stops). Accepting a red baseline -- parsed failures or
unparsed, by run-anyway or by `warn` -- writes `baseline_acceptance` (kind,
the failures or the unparsed record, who, when), records a `baseline_accepted`
timeline entry, stands as a `baseline_accepted` notice while the workstream is
open, and adds a "Baseline at provisioning: red, accepted" section listing
every accepted failure to the PR body.

Current active-operation reads treat `resolving`, `merging` and non-failed
`provisioning` as running absent failure/blocked evidence. Merge/resolve probes
can report interrupted execution; provisioning relies on the run claim. These
rules depend on additional run and operation evidence described below.
Implementation details are in
[Architecture](docs/ARCHITECTURE.md#current-activity-readers).

### FSM activity authority

Entity FSM contracts define legal macro-state transitions and guards. The
implementing, provisioning and merging sub-FSM definitions below describe their
stage progression and exits. The FSM's `RequiredActivity` selects execution
evidence; server-bound `ActivityProviders` collect it outside atomic admission.
`ComputeRuntimeStatus` interprets the result, and clients render it without
stage-based activity overrides. One server function,
`server/internal/api/story_status.go` (`deriveStoryStatus`, then the waits in
`storyStatusWaits`), answers a story's `runtime_status`, `waiting_reason` and
capacity wait, and the dashboard, the typed detail, the list, the snapshot, the
in-flight list and chat serve that answer. Its waits, each read from the record
that wait already keeps: over running, the wait for the story's runner to come
back (the runner's return hold); over running or idle while the story's merge
workflow is open, the merge's wait for its turn in the merge queue ("waiting for
its turn to merge", read from the `acquire_lock` substage the merge stamps before
it enters the queue, at `pr_open`, `pr_approved` or `merging`) and, at `pr_open`
without that stamp, its wait for the forge to say whether the PR can merge
("waiting for the forge", read from the merge-stop notice with verdict
`await_forge`, which stands across the wait's continue-as-new and until the
merge records again, so the stamp decides first); else the wait in its runner's
queue for a slot. A merge answer the read already collected is reused; a merge
whose liveness cannot be read fails the read with a 503, except on the
dashboard, where that row reads `unknown`. The same answer, read after its
waits, says whether work executes for the story and whether its next steps are
withheld. The activity indicator (`show_activity`, on the dashboard rows, the
typed detail and the snapshot) shows only while an agent, a run that holds its
runner slot or a publisher executes: `runtime_status` reads running and no hold
acknowledgement of the story's stands, or while the short label
(`transitional_status`) is served. The server decides the label's liveness by
its own clock: present and not past its expiry (no expiry: alive until its
holder clears it). It is served only while alive and the story is in no wait;
otherwise the label and its expiry are both served empty. It leaves
`runtime_status` as it is, and clients show it in that word's place without
judging any expiry. A story waiting for a runner slot, its turn to merge, the
forge, its runner or a restart hold does not show the indicator, and a runner
registration (`is_running`) does not either.
Whether standing records' recorded next steps are withheld is the snapshot's
`steps_withheld`, its `work_in_flight`: `runtime_status` after the waits running
or waiting, or the stage's own workflow open (merge at `merging` and on a PR at
`pr_open`/`pr_approved`, resolve at `resolving`), so a docs update waiting for a
slot over an idle story withholds them; every surface reads that field. The JSON contracts do not yet declare activity owners.

A macro-state alone is insufficient evidence that execution has stopped:
human-gate workflows remain open while waiting, in-place operations can run
without moving state, and merge finalization continues after code reaches
`merged`. Story planning owns `plan:{project}:{number}`; the project-scoped
`pm:{project}` section serializes its shared-artifact writes.

A retained merge substage is phase history, not proof of activity. After
`merged`, runtime status requires the merge workflow to be open; a failed
execution lookup fails the read rather than reporting running or done.
The same rule applies to run, resolve and provisioning activity. Agent registrations
count only while their wrapper is live. A pending dispatch without a confirmed
execution is indeterminate, not a safe stopping point. Admission and housekeeping
remain conservative on lookup errors; that refusal is not evidence for a spinner.

#### Current contract gaps

- A normal clarification exit writes `blocked_clq_at_select` (or the
  implement/adjudicate/breakdown variant) before clearing the run claim and
  recording a blocked result. A bare `clarification_check` can remain when
  that best-effort marker write fails. Restart has a separate activity
  classifier and can disagree with the stopped result.
- Publish visibility still suppresses lookup errors; it does not yet share the
  explicit error result used by runner and active-operation reads.
- Breakdown, merge gate, final review, in-place operations and post-merge
  archive are not fully represented by the entity's macro/substage pair.
- Implementing and merging validate known same-domain transition pairs;
  provisioning validates names only. Failed prior-state reads can skip
  validation, and stage writes have best-effort failure paths.

The [current reader inventory](docs/ARCHITECTURE.md#current-activity-readers)
records the existing implementations and their boundaries.

### Story ownership

An ordinary story has zero workstreams before its claim and exactly one
implementation workstream after it; the workstream is the story's execution
detail, not a sibling. An Arc never executes and owns none, and each Arc child
follows the same rule. Lineage an earlier attempt left after its row was
deleted is attributed history of the single implementation. A closed
workstream kept after the story's close or abandon keeps its story link with
the story's forward link cleared: it is the story's single ended
implementation, and reopening the abandoned story restores the story's forward
link (`LockStoryToWorkstream`) back to that workstream in the reopen
transaction. The link is the story's number within the project
(`workstreams.story_number`), so every alias of the story names one owner;
reads still serve the textual `story_id`. Temporal executions are unaffected.
The claim (`LockStoryToWorkstream`), the unique index
`idx_workstreams_project_story` on `(project, story_number)`, the
pre-migration refusal (rerun `hashd internal migrate-dbs` once resolved) and
the archive refusal enforce it; the index's down migrations keep every row. Details: [Story workstream ownership](docs/ARCHITECTURE.md#story-workstream-ownership).

### Stage

A **stage** is a workflow position with defined inputs, outcomes and transitions.
Re-execution is permitted only under that stage's retry and mutation contract:
crash-safe activities can retry, while one-shot mutations retain their single
attempt. A shared stage name does not make every operation idempotent.

Transitions change the current workflow position. Re-entry uses current-cycle
artifacts and durable operator guidance under their documented scope; persisted
review and transcript history remains available to operators. A historical
verdict does not become the new attempt's result merely because it is stored.

The macro FSM enumerates the stages. See **State Diagram** above for the canonical list and transitions.

#### Additive flow state

When stage A → B → A happens (e.g., implementing → review → implementing on a rejection), the second visit to A starts with:
1. Original inputs to A
2. Plus the current-cycle artifact from B (e.g., the just-completed review's actionable feedback)

The terminal output of the first A is gone (replaced by the second A's output). Historical feedback and summaries remain queryable for humans, but they do not accumulate into per-commit reviewer or implementer prompts.

### Status

A **runtime status** is the read-side projection at the workstream's current
stage. Its values combine macro-state, execution and outcome evidence.

| Status | Meaning | Computed from |
|---|---|---|
| `unknown` | Execution liveness could not be determined for this read; neither running nor stopped is established | A required activity probe failed or timed out on the dashboard read. The row carries `running_unknown` and the original `activity_diagnostic`, including its cause. Uncertainty outranks transitions, pause and waiting overlays; activity animation is withheld. Independently recorded failures remain visible. This read state changes no stored stage or run outcome, and a later successful read clears it |
| `running` | Process attached, work in progress at current stage | `runner_pid`/`runner_run_id` alive AND `last_run` incomplete; OR an outer-leg `runner_stage` stamp (`merge_gate` / `final_review`) confirmed by run-workflow liveness — the tail of a run executes with the claim already deregistered, so the stamp is all it writes, and it outranks a `blocked` run row because the gate's fix-commit exit sets one and keeps working. In an active-operation stage the stamp is ignored: a gate that exits on a conflict preserves `merge_gate` and nothing clears it, so it rides into the `resolving` / `merging` that follows, where that stage's own workflow is the liveness. OR active-operation stage (`resolving`/`merging`/non-failed `provisioning`) with its operation workflow open. At `resolving`/`merging` a live operation workflow outranks a retained `failed`/`blocked` run row — the run is the failure the operation is recovering from, and its failure stays in `current_errors` — unless a blocking clarification is pending; OR an open publish workflow (`pr create` / `pr push`); OR an open automation run (`automation:{project}:{ws}:{action}`), at any stage including `merged` and `closed` (the run can still be acting or recording after the workstream finished), which outranks a retained `failed`/`blocked` run row and leaves `current_errors` as they are, because an automation acts on a standing condition and never retires it; OR a `merged` workstream with an [unfinished archive](#unfinished-archive) whose archive owner is open |
| `blocked` | Waiting for external input (clarification, human review, conflict resolution, post-rebase merge-test recovery, etc.) | `last_run.status == "blocked"` (at `resolving`/`merging` only when the operation workflow is closed, or a blocking clarification is pending); `merge_test_failed` with latest run failed |
| `changes_required` | Reviewer requested changes. Internal review-loop exhaustion parks at `awaiting_human_review` (runtime `blocked`). A forge rejection preserves the PR state: reject creates a FIX; merge checks the forge again. Neither approve nor run clears a forge verdict. Never shown for active-operation stages | Latest review verdict is request changes; OR the latest merge stop recorded a forge CHANGES_REQUESTED verdict classified **at-head** ([revision test](#the-head-test-on-a-forge-changes-requested-verdict)) |
| `failed` | Previous run errored, retryable via re-dispatch | `last_run.status == "failed"` (at `resolving`/`merging` only when the operation workflow is closed, or a blocking clarification is pending); OR a `merged` workstream with an [unfinished archive](#unfinished-archive) whose archive owner is closed |
| `idle` | Stage entered, no run has executed yet. Never shown for active-operation stages | No `last_run` record for current stage |
| `interrupted` | Runner or operation flow exited without writing a terminal result, unintentionally | `runner_pid`/`runner_run_id` dead AND `last_run` incomplete; OR active-operation stage whose operation workflow is closed. An outer-leg stamp never produces it: a blocked gate exit preserves the stamp deliberately while the run workflow closes (a failed one clears it), so a closed workflow beside one is the ordinary shape of a parked workstream. That evidence falls through to the branches below it — `blocked` off the run row, a review verdict, `idle` |
| `done` | Terminal entity stage reached and nothing left to finish | Stage in terminal set (`merged`, `closed`, `closed_no_changes`), except a `merged` workstream whose archive is [unfinished](#unfinished-archive) |
| `waiting` | The workstream's run waits for its runner to come back after a server restart, or for a slot on its runner | A workstream placed on a runner that has not reconnected on a compatible version since the server booted (see **Restart holds**, the wait for a runner), over an underlying `running`, or waiting in its runner's queue (the wait for a runner slot), over any underlying value: queued work has not started whatever the story's own state reads, as for a decision taken at a human gate while the park still reads `blocked`, or a docs update dispatched after a failed run while the story reads `failed`; the reason is served beside it as `waiting_reason` ("waiting for runner <name> to come back", "waiting for runner <name> (<active>/<capacity>)") and displayed `<stage> / waiting (<reason>)`, and a wait for a slot is typed as `capacity_wait`, its runner, on the workstream, snapshot and list reads. Applied after `paused`; every other value keeps precedence, and every gate keeps reading the underlying value. A waiting state, never a failure: it has no deadline. Also the wait for the story's planning: while a replan has returned the story to planning and it holds the lane (any story state but `approved`, whose lane starts with `hashd run`), a workstream reading `idle` reads `waiting` with the reason `story: <story status label>` (for example `story: Draft`, `story: Arc Proposed`); it applies over `idle` only, after every other wait, and is display only: gates, next steps and work in flight read the underlying `idle` |

#### Unfinished archive

A merge lands the code and sets `merged`, then runs the post-merge archive
(docs update, REQS burn, story completion, worktree cleanup; the docs update
and REQS burn run only in the modes in which `mergeflow.ArchiveAdmission`
admits them, `repo` and `local`, as [Spec Mode](docs/REQS.md#spec-mode) describes).

In `spec_mode repo` for a PR landing (`MergeMode == pr`, whether hashd-,
forge-, or person-merged, external merges included), the archive completes the
landing record before registering destinations and skips any documentation
artifact the PR already delivered: SPEC is skipped when `landing.SourceCommit`
is recorded as `merge_doc_update`, or the merge gate's documentation step
completed on it -- by committing documentation or by finding nothing to change,
recorded in `merge_gate_docs_checks` -- including clean rebase replays of
either, never when `spec_repo` names another repository, whose separate SPEC
obligation the code PR cannot satisfy, and REQS is
skipped when the requirements destination is the workstream's repository and base
branch and `reqs.RemoveStorySections` extracts the story's text at
`landing.TargetCommit` and finds none at the landed commit (`MergeSHA`, or
`SquashCommit` for a squash) in the repository's already-fetched objects,
recording that extracted text in the burn checkpoint instead of
running `DeleteRequirements` and `AppendDescopedToReqs`. When nothing remains
to write, archival finishes without committing or pushing to the base branch.
Any artifact the merge did not deliver, any case where the archive cannot
establish what merged (no landing, empty `SourceCommit` or `TargetCommit`, or a
failed read), REQS in another repository or branch, direct merges, and
`spec_mode` `local`, `external`, and `none` keep the post-merge writer
unchanged.

The archive finishes locally before it delivers any documentation. Under the
`merge-archive-prepare-first` / `run-archive-prepare-first` version pins
(`MergeInput.ArchivePrepareFirst` / `WorkstreamRunInput.ArchivePrepareFirst`,
selected only when `ArchiveChuteFIFO` is chosen), SPEC preparation runs outside
`mergelock:{project}` and outside the `reqs-lock:{project}` and
`spec-lock:{project}` artifact locks, before the archive joins
`mergequeue:{project}`: for a pinned pushing direct merge, `merge_local`
publishes the checkpointed code merge before releasing `mergelock:{project}`
(so no intervening direct merge can overtake an unpublished landing while
preparation runs; a publication failure stops immediately as an unfinished
archive without running `prepare`). `runMergeArchiveLocked` stamps `finalize`
first (so the merged workstream reads as an unfinished archive while preparing
and waiting, never `done`), records the already-merged landed row once before
preparation, and runs the `prepare` pass (`ArchivePhasePrepare`) while holding
its runner slot, releasing the runner's shared clone locks on both primary and
requirements/document-store repositories before launching `pm_docs` (keeping
only per-workstream workspace exclusions) and returning the runner slot on
enqueue. An archive whose documentation destination has not completed the
documentation upgrade (M032, read from the upgrade's ledger) prepares nothing
outside the lock. A pause does not stop an archive: it finishes a merge that
has landed. A restart hold at the chute boundary leaves the queue with no
position, preserves the checkpointed preparation (`SpecPrepared`), and
re-enqueues at the tail once released. Once admitted, the archive takes
`mergelock:{project}` and the REQS and SPEC artifact locks and runs the whole
archive pass (`ArchivePhaseWhole`), as executions without the version pin do:
it reuses the checkpointed SPEC preparation when valid (and generates SPEC
itself when none is prepared), burns REQS, commits every documentation
destination, reconciles each commit with its fetched destination (mechanically
replaying cleanly onto a moved destination, local or remote), and validates it.
When a prepared documentation commit conflicts with its destination, the whole
pass discards it and generates again inside the lock, once for each destination
in a run, and stops deterministically (`documentationConflictedTwice`) when the
regenerated commit conflicts too. Then the burn is recorded, the story
finalized, the implementation worktree removed, the current-workstream state
cleared and the agent streams retained. Each step is checkpointed, and the
local completion last. Only then is each SPEC and REQS destination pushed, or
advanced locally when the archive does not push; a destination `spec_delivery`
selects `pr_manual` or `pr_merge` for is published on its story branch with its
pull request opened, and the pull request's opening -- never the branch push
alone -- is that destination's delivery, with `pr_merge`'s merge attempt
settled first. A delivery that fails, a
protected-branch refusal among them, returns its Diagnostic and keeps the local
completion. Its destination stays unconfirmed, and its prepared worktree,
commit records and refs stay with it. A re-run delivers what is still owed. It
repeats no local step and generates no documentation again. Once any local step
is checkpointed the preparation
stands: a replay resumes the remaining local steps, and a conflict with a
destination that moved since keeps the replay's own failure. The archive records
`completed` only once every destination is delivered, so until then the
failure stands as the archive's stop.

A `merged` workstream's archive is **unfinished** when either holds:

- it has an archive-failure stop -- a `merge` `operation_result` fault carrying
  `archive_failure_class`, or, recorded before that key existed, titled as an
  archive failure (`mergeflow.ArchiveFailedTitle` / `ArchiveRefusedTitle`;
  events are not rewritten) -- newer than the archive's last `archive` event
  with status `completed`, even when a later attempt has started since. An
  archive records `started` and then `completed`; a re-run that finishes a
  deferred publication of an already-completed archive records both again, so
  its stamp stands while it runs. A re-run that finds nothing left to do
  records the completion again only over such a standing stop or over a
  `started` no completion followed (a publication interrupted after it
  published), so a clean replay records nothing twice. Only a completion
  retires the stop, outside the
  [retire rules](#stopped-operation-records): a re-run writes its landed
  (succeeded) `merge` row before its archive runs, and a re-run that fails
  earlier, or finds the merge lock busy, writes a newer `merge` row too, all
  while the archive is still unfinished;
- a merging substage stamp is retained (`fsm.HasMergeTail`) and the
  archive's newest `archive` event is not a completion. A completion retires a
  stamp the merge workflow's exit backstop failed to clear after the archive
  finished. A completion that could not be read is a failed read, not an
  absent completion: the merged workstream's read fails rather than guess.

`fsm.ArchiveUnfinished` derives it from `fsm.ArchiveEvidence`; the reads take
both facts off the same rows that build `current_errors` and the newest
`archive` event, and pass them to `ComputeRuntimeStatus`, so every surface
answers alike. The archive's owner (`fsm.ArchiveActivity`) is
the merge workflow, or the run workflow when its external-merge reconcile runs
the archive inline; it is probed even with no stamp, because the merge
workflow's exit backstop clears the stamp and a re-run from `merged` runs its
begin step before it stamps `finalize` again (ahead of preparation and queue
admission).
The merge workflow's admission release writes no generic stop over an archive
failure, which records its own. Readings:

| Archive owner | runtime_status |
|---|---|
| open | `running` -- the archive (first run, `hashd merge <ws>` re-run, or the external-merge reconcile) is finishing |
| closed | `failed` -- the archive stopped; `hashd merge <ws>` re-runs it from its checkpoint |
| (archive complete) | `done` |

The archive-failure stop stays in `current_errors`, served once, until the
archive completes. Its `output_tail` is an excerpt; the archive activity
stores the failing command's whole capture before the activity
boundary, and the stop's `output_transcript_id` names that record. Closed
stages run no archive and always read `done`.

**Recovery.** `hashd merge <ws>` on the `merged` workstream re-runs the
archive from its checkpoint: `start_merge` from `merged` is a self-transition,
offered while no merge workflow runs, and its route rows note that the route
is not used. The story's reads name the condition in `archive_unfinished`, and
the story detail serves the same merge rows beside the workstream's failure
row, so the recovery is offered from either entity. `GET /dashboard` lists the
story while the archive is unfinished even when it is already `implemented`
(the archive marks it before recording completion), and the Web dashboard
gives an unfinished workstream no story row joins a row of its own; both keep
the owner filter.

**Janitor rule.** The engine janitor re-runs an unfinished archive at most once
per recorded failure (`sweepUnfinishedArchives`). On each housekeeping sweep it
decides each `merged` workstream whose archive-failure stop stands under the
project lifecycle lock, which every merge dispatch admits under: a held lock
leaves it for the next sweep. Holding it, the janitor asks the archive owner
(fail-alive: no answer, no action) and, with the owner closed, reads the
standing stop again, so nothing can finish the archive or record a newer
failure between that read and the action. It keys on the stop's events id:

| The standing stop | The janitor |
|---|---|
| `retryable`, recording `archive_push`, not re-run by the janitor | dispatches one re-run through the same merge dispatch as `hashd merge`, with no initiating account, the stop's id in `MergeInput.RetriesArchiveFailure`, and publishing exactly when the failed archive did (`archive_push`). Its `engine_cleanup` row `archive_rerun_dispatched` naming the stop (`failure_event_id`) is written in the admission transaction: a dispatch refused before admission records nothing and the next sweep decides again, and a workflow start that fails after it leaves the one attempt spent |
| `deterministic`; or carrying `archive_retry_of` (the janitor's re-run recorded it); or still standing after the janitor's re-run ended; or not recording `archive_push` | escalates once: a `blocked` event linked to the workstream and its story, naming the failure (`failure_event_id`) and `hashd merge <ws>` |
| already re-run (re-run still open) or already escalated | nothing |

The same sweep discovers durable `merged_dispatch_refused` watch records
independently of watch polling, including workstreams still at `pr_open` or
`pr_approved`. Under `tryLockProjectLifecycle` it rechecks the canonical forge
merge, person backing (or hashd auto-merge authority), current state, personal
admissions, prior automatic receipts and archive completion. Contention, active
merges, live archive owners and uncertain liveness wait; `merged_unattended`,
initially admitted archives, completed archives and closed workstreams receive
no refused-dispatch recovery.

For this family, `dispatchMergeRequest` runs as the story owner with the
original `ForgeMergeID`. Exactly one `archive_rerun_dispatched` receipt naming
`forge_merge_id` commits through `RecordAdmission`. A pre-admission refusal
updates the full typed refusal evidence without spending the attempt or
escalating. Admission spends it even if startup fails. Once that attempt ends
unfinished, one durable `blocked` escalation links the workstream and story,
names the forge record and `hashd merge <STORY>`, and requires personal recovery.
The forge record is settled before ordinary failure recovery, so a new archive
failure, including a credential failure, never grants this family another
automatic attempt. Personal admission permanently supersedes its automatic
recovery. Ordinary retry and credential continuation rules remain unchanged for
archives outside this family.

A re-run's archive failure carries `archive_retry_of`, so the janitor reads it
as its own and never retries it. The re-run's execution starts after
`merged_at`, so the OPEN pass gives it `terminalCancelGrace` from its own start
and never cancels it.

Review outcomes and activity answer different questions. A changes-requested
review records what needs correction; it does not establish that an operation
has stopped. A forge review applies to the published revision it identifies,
not automatically to later local or published changes. Missing review identity
must not be presented as a confirmed current-head rejection.

Publishing is workflow work even though it does not produce an agent verdict.
It must not erase the standing review or failure that the operator still needs
to see. Workflow activity and review outcome therefore remain separate facts;
consumers must not define different working/waiting rules to preserve a verdict.

**Current implementation:** the server exposes both
`runtime_status` and `runtime_status_excluding_publish`, and restart adds its
own state classifier. Their existing
consumer mapping and probe behavior are recorded in
[Architecture: Current activity readers](docs/ARCHITECTURE.md#current-activity-readers).
The state and liveness contracts above describe their current boundaries.

#### Publish liveness

[Current probe behavior and per-site consumer table](docs/ARCHITECTURE.md#current-activity-readers).

#### Workstream action availability

Clients offer an action from the server's `available_actions`: a row's availability,
label and note decide it, and a missing row offers nothing. State and runtime fields add no gate of their own.
Replan is withheld at a merge-gate stop once every micro-commit is complete.

Go uses the `run` row and dispatches `hashd run`, including at
`merge_test_failed`, where it re-runs final review and then the merge gate.
Go anyway uses the separate `run_anyway` row, offered only at `provisioning`
with recorded baseline failures or an unparsed baseline, or at `merge_test_failed`
with an all-baseline test failure. It requires the Go prerequisites, including a
pipeline-forward action. At a merge-gate stop that cannot be overridden, its
unavailable row explains the refusal. Merge conflict resolution is offered
only for `merge_conflicts`; rebase conflicts have their own resolution row.
At `merge_conflicts`, Merge is the retry after the conflict has been fixed by hand.
At `ready_to_merge`, `pr_open` and `pr_approved` with no pipeline-forward
action, Go is still offered while a FIX bound to the story's merge-gate record
is undone and a judge CANT_TELL question blocking that FIX is answered with a
`hashd run` pick (Merge-gate recovery); without such an answer it reads the
no-pipeline-forward refusal.
Go and Go anyway are withheld while a pending blocking question would stop the
run at its clarification check. Answer is the way forward; after the question
is answered, availability is evaluated from the resulting state.
Append-only guidance uses `feedback`, a state-table verb: guard-less
self-loop rows admit it in every stage an agent can still run for the workstream --
`provisioning`, `active`, `implementing`, `awaiting_human_review`,
`ready_to_merge`, `final_review_with_concerns`, `merging`, `merge_test_failed`,
`merge_conflicts`, `resolving`, `rebasing`, `pr_open` and `pr_approved`, while
work runs too -- and `merged` and closed workstreams (`closed`,
`closed_no_changes`) refuse it (`lane.position.merged` / `lane.position.closed`),
because no agent will read guidance appended there. It
stays available while execution is held, subject to ownership. Editing a microcommit remains a
separate action. Close abandons the linked story; it does not return that
story to the approved queue.

At `final_review_with_concerns`, the proceed decisions are **Merge anyway**
(the existing merge, despite the concerns, only with a current final review and
normal merge availability), **Reject** (carry the concerns into a FIX), and
**Approve**: it continues to the merge gate as an approving final review does,
with no fix commit and no second final review. With every finding of the latest
final review dismissed by a ruling (`hashd workstream acknowledge <story>
<review>#F<n>`) it needs nothing more. While findings are open, Approve needs
confirmation (`hashd approve <story> -y`; the row's `confirm` names the count),
is refused without it with every open finding named, and once confirmed records
an `approve` ruling setting each open finding aside.
The server withholds Go and Go anyway with the reason and refuses either run
command before dispatch; neither means re-run final review.

#### Stopped-operation records

Diagnostic content is normalized once by the server from its owning review,
clarification, provisioning, run or operation record. The FSM and
operation-result selectors still own currentness and retirement; normalization
adds no lifecycle. Recorded help remains available as advice in expanded
diagnostics, while executable controls use `available_actions` and its guards.
The field and evidence contract is in `docs/ARCHITECTURE.md`.

An async operation that stops -- a merge waiting on a review, an add-commit the
planner declined, a plan split that failed -- records an `operation_result`
event, and the workstream reads surface what still stands. Read by
`server/internal/api/current_errors.go` for both `hashd show` and `hashd list`.

**Which surface.** The row's `outcome` decides, nothing else -- apart from a
story rebase's landing, which its payload makes a notice:

| outcome | surface | operator meaning |
|---|---|---|
| `failed`, `declined` | `current_errors` | a fault: red, counted in the dashboard `[!N]` |
| `blocked` | `current_notices` | work-in-progress (waiting on a review or CI, another operation holding a lock): visible, never red, never counted |
| `succeeded` | neither, except a `story_rebase` row carrying its landing, which is a `current_notices` row (`operation_landed`; see **Rebase**) | the marker that retires older rows |
| `code_change` | neither | a declaration that the branch moved, and nothing else (below) |

**The attention total.** `current_error_count` stays the count of
`current_errors`. The workstream reads (the dashboard rows, `GET /workstreams`,
`GET /workstreams/{id}` and the snapshot) also serve `attention_count`: those
errors, counted whole before any presentation bound, plus the unresolved
review-thread roots of the workstream's current PR as the PR watch's latest
successful read recorded them, each root once by its forge id. A thread counts
whatever its body, outdatedness, author or readiness judgment, but not one
whose status the forge reports unknown (Azure's `unknown`); a snapshot whose
read cannot express resolution (Gitea's current read) contributes nothing, and
a PR the server has since recorded merged or closed counts none, as its PR
panel reconciles it. Every stage change (the status becoming a different one,
stamped in `status_changed_at`; writing the same status again is none) asks the
PR watch for its read at the change (`RequestPRWatchRead`): a running watch
polls now, a stopped one starts and, outside the PR states, reads, records and
stops. A read made before the latest stage change counts no threads, so until
the read at the change lands, or when it fails, the count is the errors alone,
never the count from before the change. Within a stage, a failed poll leaves
the last count standing. The threads add no
standing record and change neither the stage nor `runtime_status`. A poll that
moves a thread records `pr_threads_changed`, the refresh that carries a new
count.

While those threads count and reject is available, the reject row carries
`include_forge`: the rejection starts with the PR's forge findings selected,
and `hashd show` offers `hashd reject <story> --include-forge` beside any
offered merge, without a second reject among its next steps: each recorded
reject keeps its guidance and reason and gains `--include-forge`, and a
state-derived reject gives way to them. A hold, an ownership refusal
or work in flight that withholds reject withholds the default with it, and a
gate whose reject takes no forge findings (a merge-gate stop) gets none. The
count is of unresolved roots; the findings a reject selects keep their own
eligibility, so an outdated or empty thread counts in the badge and is not
offered as a finding. A root its adapter exempts from readiness
(`ReadinessExempt`) stays outside ordinary findings and Reject selection.
The ledger retains it as evidence so a matching saved triage recommendation can
be edited and submitted through Reject.

**How long a record stands.** Five rules, each a strictly-newer comparison on
`created_at` -- no timer, no recency window, no run-id match:

- **Latest per operation.** Only a later row of the SAME operation replaces
  one. A merge stop and an add-commit decline are independent. A publication's
  confirmation replaces no story rebase landing (see **Rebase**). On story
  reads, `story_note` rows are partitioned before per-operation reduction and
  folded per note by `(<event_id>:<note_index>)` against `story_note` `retired`
  resolutions, so every outstanding note from every grouped failure is served
  in `outstanding_notes` without duplicating a grouped `story_note` row in
  `current_errors` or sweeping unrelated story operations.
- **A newer declared code change** retires a row that classed itself
  `invalidated_by: code_change` (below) -- and nothing else does. Such a row is
  an answer about one specific commit, so only the branch moving can have
  changed the answer; the rules below deliberately do not reach it.
- **A newer `plan_changed`** retires an older row of the one operation that
  modifies the plan and lands a workstream-scoped row -- `add_commit` -- and no
  others. `hashd story add-commit` succeeds without a byte of the branch
  moving, so it is no answer about a forge verdict, a rejected push, a failed
  rebase or a PR closed without merging; it is a self-transition at
  `ready_to_merge`, which is exactly where a merge stopped on a closed PR parks
  the workstream. The rule is an allowlist because that is the fail-safe
  direction: an operation added later stands until something that speaks for it
  lands.
- **The story read's planning retire.** On the story read alone, a failed or
  declined row of one of the story's four planning operations -- `planning`,
  `edit`, `plan_split` and `size_offer` -- stops standing once the story has a
  workstream created after the row was recorded, compared as instants rather
  than text. Implementation beginning is the fact that speaks for a planning
  outcome: the story has moved on without running that operation again (a
  locked story cannot even follow a stale `plan_split` failure's own help,
  since the split route refuses it), and no later row of the operation is
  needed. The cutoff is the workstream's creation rather than the story's
  current stage, so an edit recorded in planning after a replan, its workstream
  parked, still stands. A story the story FSM has finished with (`implemented`, `abandoned`,
  `closed_by_person` -- the same fact that withdraws its pending decisions)
  retires the four planning operations' outcomes outright, workstream or no
  workstream and regardless of when the row was recorded: it will not run them
  again. The rule is an allowlist for the same fail-safe reason
  `plan_changed`'s is: every other story operation -- `ac_amendment`,
  `tracker_link`, `delivery_preview`, and any added later -- keeps its outcome
  standing until something that speaks for it lands. The workstream read never
  applies it.
- **A landed `succeeded`** retires older FAULTS across operations -- the only
  clearing path for operations that emit no success of their own, and what
  clears "PR #7 was closed without merging" when the `hashd pr create` its own
  help names opens a healthy PR #8. It does not touch notices: a stop that is
  work-in-progress is re-emitted by its own operation on every attempt, and an
  unrelated success says nothing about it. It does not touch code-change-classed
  rows either: a `pr push` whose remote already matches head short-circuits and
  records a success having pushed nothing, and an at-head verdict is still
  standing on the forge over a byte-identical branch. Only a declared code
  change retires those, through the rule above. A `delivery_preview` success
  is exempt with cleanup's: it read origins and wrote nothing, so it is no
  evidence that another story operation recovered, while the preview's own
  outcomes still replace one another.

**A failure started again (the live-retry fold).** A standing operation FAULT counts as started again when the deterministic workflow singleton of the row's own operation has an open execution that started strictly after the row's `created_at`. On a workstream these are `pr_create` (`prcreate:{project}:{ws}`), `pr_push` (`prpush:`), `merge` (`merge:`), `story_rebase` (`rebase:`), `pr_reopen`, `add_commit` (`addcommit:`), `ai_resolve` (`resolve:`) and `recovery_answer` (`recovery-answer:`, keyed by the clarification the row records); on a story, `planning`, `edit`, `plan_split`, `tracker_link` and `delivery_preview`, by the number-keyed IDs dispatch mints (`plan:`, `edit:`, `plansplit:`, `tracker-link:`, `deliverypreview:{project}:{number}`). Each row is matched only to its own operation's workflow. While that holds, the workstream reads (detail, snapshot, list) and the story show read serve the row folded (a folded recovery answer leaves its pending question standing): on `current_notices`, not `current_errors`, carrying `retried_at`, the retry's start time as an RFC3339 instant. A folded row is counted nowhere a current error is: not in an error count or the dashboard badge, not red in `runtime_status` (a folded at-head merge stop does not hold `changes_required`), not the stop line, no alert tier. This is not a retire: nothing is written, the event row stays in the timeline, and the next read with no such execution serves the row as an error again. The run case: a failed or blocked run counts as started again when a live runner claim names a newer run that started (its row's `started_at`, else its recorded `run_started`) strictly after the failed run ended. The newest run that is not the claimed run is then served folded the same way on the detail, snapshot and story show reads (the list serves no row for a running workstream either way), with no probe; once the claim ends the ordinary selection applies again, so a new failed run replaces it and a successful one leaves nothing. A retained run failure kept while a different operation recovers from it (`LiveOperationOverRetainedRun`, which holds no runner claim) is not folded and stays an error. It runs after every retire, so a retry that fails replaces the row (a newer row of the same operation) and one that succeeds retires it. The answer comes from the publish-liveness probe and its per-request memo, so a probe that fails, times out, runs out of batch budget or reports no start time folds nothing. Notices, conditions no operation retries (`pr_watch`, runner access stops, automation waits, the archive-failure stop, cleanup and landing records), and other operations are unaffected. A PR create or push workflow that is cancelled, or ends on an activity error it can still observe, records a `failed` row for its operation titled as cancelled or interrupted before completing, with the cause in its explanation, so the latest attempt's ending is the one served. An execution that closes without recording anything (terminated, worker gone) leaves the previous fault standing.

Record producers preserve whether an outcome depends on the published commit;
changing a branch does not clear an unrelated repository or infrastructure fault.
[Record classification](docs/ARCHITECTURE.md#standing-record-evidence-and-rendering)
describes the emission contract.

Standing records retain their diagnostic, output evidence and recovery steps.
Compact reads do not change membership or retirement. Detailed reads disclose
missing evidence rather than substitute a different historical fault. Rendering
withholds the previous attempt's record while that same operation is running;
recorded advice does not override action guards. See the
[read/display contract](docs/ARCHITECTURE.md#standing-record-evidence-and-rendering).

**Declaring a code change.** The publishers that record an outcome row write
`code_change` in it -- `pr_create` and `pr_push` through
`mergeflow.EmitPRSuccessMovedHead`, `ai_resolve` on its own success emit, and
the runner's fix push to an open PR (`runflow/commitstage.go`) under the
`pr_push` operation, because it is the same act on the same branch as the verb
-- and only when the remote head actually moved, decided by reading the
tracking ref either side of the push rather than by which leg the verb took. No
event type is read for this: `run_complete` and `run_failed` are notifications
that a run ENDED, both emitted on legs that commit nothing, and dropping a
still-true stop on one of those is the silent disappearance these records exist
to prevent.

The runner's push is the one that has to declare: it is the most frequent
head-mover there is, and it is the run a changes-requested record's own help
prescribes, so a stop it stales must drop on it rather than wait for the next
merge attempt. Every completed micro-commit publishes in every autonomy mode
when origin is configured, before the plan step is marked done. A project
without origin completes locally and records that it is not published.
Publication makes completed progress survive runner loss or a move: the new
runner rebuilds from the last published micro-commit instead of moving local
state. Every push scans outgoing
history for secrets. A fix to an existing PR uses the `hashd pr push` sequence:
rebase onto the base first, scan, then push with a lease, subject to the same
human-review rewrite decision. Pre-PR checkpoint publication does not rebase.
A run whose merge-ready reconcile finds its open PR not carrying the branch
(see "PR-state reject fold publish" below) publishes in every autonomy mode
through the `pr push` verb's own path, and declares on that verb's row.
Its row carries the declaration and nothing else. It is recorded with outcome
`code_change`, not `succeeded`, and where the push moves nothing it is not
recorded at all -- unlike the `pr_*` verbs, which record their success without
the flag. The verbs are operator-dispatched operations whose outcome is owed an
answer; this leg is not, and it fires once per micro-commit, so a `succeeded`
row here would be a cross-operation fault broom over stops a push cannot
answer. "PR #7 was closed without merging" stays true however many times the
branch is pushed to.
A FIX publication that conflicts with base stops at `merge_conflicts` and offers
`hashd merge <story> --ai-resolve`. Successful resolution publishes the retained
work and resumes the ordinary run to finish the same FIX, without implementing
it again. Failed resolution leaves AI resolve available for retry.

The merge flow's own pushes (the publish leg, the `pr_open` rebase, the
pre-merge rebase and the approved-path force-push) stay silent, and the cost is
a record that outlives its commit rather than one that vanishes: they run
inside a merge dispatch that records a row for that attempt, so the merge stop
they could stale is replaced by the latest-per-operation rule, and only a
record of a different operation can outlive them.

**PR-state reject fold publish.** A reject at `pr_open` or `pr_approved`
appends the FIX and moves the workstream to `active` with its PR kept open, so
an open PR no longer proves it carries the branch. A workstream enters
`pr_open` or `pr_approved` only when its branch is on the PR. The merge-ready
reconcile (`runflow.ReconcileMergeReadyPR`) compares the branch tip with the
PR head the forge reports (`mergeflow.ComparePublishedHead`). Equal, it
returns the workstream to `pr_open`. Ahead, rebased, diverged, behind or unverified (a
forge status read that fails is unverified; only a workstream already in a PR
state is left where it is then), it leaves the workstream at
`ready_to_merge` -- or, already in a PR state (a merge gate rebase moved its
tip), where it is -- with the push `PublishAdvice` names
(plain `hashd pr push <ws>` when the branch is only ahead or holds the PR head's commits rebased, `--sync` otherwise)
on the state change's reason. In every autonomy mode the run publishes
through that push's own path
between the reconcile and final review (`mergeflow.RunPRPush`: base sync, lease-guarded push,
the `pr_push` operation_result with its `code_change` declaration when the
head moved, the approval reconcile and the publication record), as its own
claim owner, and the push's route returns the workstream to `pr_open` --
only while that run still owns the workstream. A publish that rewrote the
branch (a `--sync`, a rebase onto a newer base, a heal) sends the run back
through the merge gate and reconcile on the new tip before final review. A
run's own publish whose branch moved during the push fails rather than
completing over a tip the PR lacks. Every push route into
`pr_open` (from `ready_to_merge`, `final_review_with_concerns` or
`merge_conflicts`, the run's publish or the operator's push) also needs the
revision the push confirmed still at the local tip; a branch that moved during
the push keeps its state. The `hashd pr create` publish leg's already-linked
path, and every approval the PR watch writes (a `pr_open` workstream's first,
and the replacement when the PR head moves under an approval), make the same
forge-head test: a green forge read over local work the PR head lacks writes
no approval. In
gatekeeper and supervised the workstream stays at `ready_to_merge` for the
operator's push. The run's own runner claim does not refuse that publish's
rebase legs; any other run's does, and once another run has started on the
workstream the publish is refused even after that run has released it, and
whether or not a rebase runs. A publish that fails records its verdict as the
`pr_push` failure row and ends the run `failed` at stage `pr_fold_publish`,
leaving the workstream where the reconcile left it. At `ready_to_merge` that
failure reads `failed` until a publish takes it to a PR state; at a PR state,
which a publish moves nowhere, it reads `failed` until a push moves the
remote head after the publish failure (an operation_result declaring
`code_change` newer than the run's `ended_at`, which the failure stamps); a
success that published nothing, such as the parity short-circuit, does not
retire it, and a later failure does not bring it back; operation_result rows
that cannot be read prove no publish; its `run_failed` carries the
verdict's help, which names the push, and the run's release leaves that verb
available. Every decision that the branch is on its PR reads the forge's own
PR head at that decision and compares it with the local branch tip
(`mergeflow.ComparePublishedHead`): the merge-ready reconcile, the `hashd pr
push` up-to-date short-circuit and the `hashd pr create` publish leg for a
workstream that already holds a PR. These reads run in the publish workflows,
never in the request: a plain `pr push` whose watched PR head equals the local
tip is refused at the endpoint from the PR watch's stored head with no forge
read, while `--sync` and an absent or unverified watched head still dispatch;
the `hashd pr create` endpoint answers "PR already exists" and, for a workstream
holding that PR outside a PR state, dispatches the create workflow's publish
leg alone, which pushes nothing; while it runs the workstream reads `running`
and `create_pr` is withheld (`no_active_work`), and it records a `pr_create`
success only when the branch is on the PR, so a standing `pr_push` failure is
not swept over unpublished work. A push's own `create_pr` landing is never
refused by that create. Either advance lands only from the status the
verb was dispatched from; a push that finds the workstream moved records the
same state-moved failure as a push that landed. Never
`origin/<branch>`, which an
unconfirmed push or a missed fetch leaves matching the tip while the PR lacks
the commits, and never run history; a head that cannot be read or compared is
not on the PR, so the push runs or the workstream stays at `ready_to_merge`.
The run's own publish follows
its `merge_gate` stamp, which, like its `final_review` stamp, does not count
as a conflicting runner for the publish's rebase legs.
Both records also list
every commit the PR head lacks (`git log` from the head origin itself reports
for the branch to `refs/heads/<branch>`, not from the local `origin/<branch>`
lease snapshot a refused push leaves stale, or from the base branch when the
branch was never published), served as one fact per commit with its short sha
and subject; a list that cannot be read, or that would push either record's
whole encoded input past the activity payload limit, is stated as such on
that record (with the `git log` that reads it), never omitted or clipped.

#### Stored-reference notice

Once per run, hashd checks each stored reference the story reads -- the newest
capture of each live link of the story -- against the item's current change
value, and records what it found as one `stored_references_checked` event,
linked to the workstream, story and run. A run that already has the record
(an activity retry, continue-as-new or resume) records nothing more. The
record carries every reported reference whole: its canonical reference, title,
outcome (changed since it was captured, no access, or could not be checked),
the recorded and current values when known, and the reason. A changed Figma
reference says the file changed, not necessarily the frame.

The check is advisory. The stored copy stays the story's record and is what
the story keeps reading, whatever the check finds; taking up a change means
capturing the story again.

The story's `stored_references_reported` notice is derived on read from the
workstream's newest record, on the detail, snapshot, list and dashboard reads,
and cites its event. It stands only while that record reports something: a
later run's report replaces it, and a later clean check (a history-only record
with nothing to report) clears it. It is never in `current_errors`, never
counted, never decides `runtime_status` or a stop line, and withholds no verb
from `available_actions`.

#### Alert tiers

Every standing row -- error or notice -- carries a `tier`, one of three alert
tiers the server picks from the row's `kind` when it serves the row. One table
in `server/internal/fsm` (`alert_tiers.go`) holds the mapping and the display
durations; clients never compute a tier, and they take the duration from the
server.

| tier | display duration | kinds |
|---|---|---|
| `ordinary` | 20 s | `clarification`, `arc_decision`, `review_blocker`, `required_change`, `unknown_target_repo`, `target_repo_disagrees`, `operation_continuing`, `operation_cancelled`, `operation_discarded`, `operation_landed`, `stored_references_reported` |
| `bigger` | 60 s | every other kind: `run_failed`, `run_blocked`, `interrupted`, `provision_error`, `baseline_failure`, `discovery_failed`, every event-row kind, every other `operation_<outcome>` (`operation_blocked` included, which only reaches notices) |
| `sticky` | none: stays until dismissed | none: no standing kind is sticky now |

A kind the table has no entry for is served as `bigger`, and the server logs a
`WARNING:` line naming the kind, once per kind per process. A test fails when
any kind a producer declares has no entry.

#### Alerts

In team mode, project visibility is checked before an alert is raised for a
recipient and again when existing alerts or event frames are read. Removing a
private-project membership ends its future delivery, including on open streams.
Owners and admins retain visibility.

Alerts are raised by events, never by observing state. The publisher
hands every committed frame to one mapping (`eventbus/alerts.go`), which
raises or clears an alert, and the server writes one row per recipient in the
system database (`api/alerts.go`).

**Source.** Every alert records what raised it: a story (a workstream's frame
naming its story), a conversation, an account, a tracker watch, or the server
itself (`system`), with that source's id. The subject is the source's label, composed when it is read, so a retitle
or a rename reads current. A story reads `<label> · <title>`; a conversation
`<project> · Chat: <title>`, or `<project> · Chat <id>` while it has none; the
server `hashd server`.

**Key.** `kind:<source id>`. Message text is never part of it. One row is
active per recipient, project and key: a raise while it is active merges into
it (time, text, count + 1); after a dismissal, a clear or expiry the next
raise inserts a new row.

**Recipients.** In team mode a story alert goes to the story's owner only (no
owner, no row), a conversation's to whoever reads it (its target's owner, or
its creator for a project chat; no one recorded, no row), and a system alert
to every active owner and admin. A gate-age reminder goes to its story's
owner while that user is `active` and can view the project; with no owner,
or an owner who is not active or cannot view the project, it goes to every
active owner and admin, since a stale gate with
nobody to act on it is the case the reminder exists for. A stored
credential's expiry notice goes to its owner (none for an unowned credential),
and a project's own connector account's to every active owner and admin, who
may replace it, whoever set it; one demoted since its raise no longer reads it
or is sent it. A harness release notice is a system alert held to the same
current-authority rule: only an active owner or admin is sent it, reads it
(active or in history) or dismisses it, one by one or in bulk, and one
promoted since is sent a standing notice at once, by the reconcile the
promotion queues. In solo mode all go
to the solo user. A
watch alert goes to the watch's owner within its project, subject to project
visibility in team mode, and to the solo user in solo mode; a named project
watch's goes to its credential holder, whose account the failed scan read
with, never to every administrator, and its next failure after a credential
transfer ends the former holder's row.

**Urgency.** `low` and `normal` expire after the `ordinary` (20 s) and
`bigger` (60 s) display durations above; `critical` stays until dismissed or
cleared. A story failure alert (the `<operation>` and `run_failed` rows below)
is the exception: its urgency stays `normal`, but it does not expire,
standing until its failure resolves or is superseded, or a person dismisses
it. It is still served with an `expires_at` its urgency's display duration after it first showed. Expiry is a read filter; a row becomes visible 1 s after its raise,
so one raised and cleared within that second is never shown.

| kind | raised by | urgency | cleared by |
|---|---|---|---|
| `<operation>` | `operation_result` `failed` or `declined` (`blocked` and `code_change` raise nothing, except `pr_closed` and `mcp_owner_auth:"{server}"` below), raised only while the story's operation-result reduction (the one its standing errors read, **Stopped-operation records**) still serves that occurrence, so a raise delivered after its failure resolved, or after a newer failure of the operation, raises nothing; a planning failure before any workstream exists included. It does not expire. A repeated delivery of the same failure merges into its row; each later failure, a retry failing again within seconds included, is a new occurrence, ending the row it replaces as cleared and delivered anew | normal | the reduction no longer holding the failure, checked on every `operation_result` and timeline entry of the story, every `state_changed`, `run_started`, `plan_changed` and resolved `clarification_changed` of it or its workstream, and every `story_changed` in its project (another story's move can retire it): another operation's success, a later planning attempt superseding the earlier one, the story closing, the archive completing, an Arc's dependents released. A `runner_access_stop` ends per placement. An outcome of the same operation that is no fault clears it only when the reduction agrees (an archive failure stands through a blocked merge stop). A failure folded under a live retry still stands. A dismissed row stays dismissed, its first end kept in history, and the resolution still ends its automation condition; a distinct later failure raises a new row |
| `mcp_owner_auth:"{server}"` | `operation_result` `blocked` when an owner-authenticated repository MCP server is omitted; action `hashd connector login mcp --destination <url>` | low | nothing; it expires |
| `connector_watch_scan` (`connector_watch_scan:watch:{owner}:"{connector}"`; a named project watch's `connector_watch_scan:watch:@{name}:"{connector}"`, the rule's own whoever holds it) | a failed scan's `operation_result`, reported once per scan run; a scan of a rule saved since reports nothing | critical | the next scan of that watch or rule that ends without failure, which clears no other watch's or rule's |
| `run_failed` | `run_failed`, raised only while the workstream's standing rows still hold that run's failure (as its run row, a provisioning error or a failure event the run recorded, such as a substage timeout); it does not expire, like `<operation>` | normal | `run_complete`, or the workstream's standing rows no longer holding a failed run, checked on the same frames as `<operation>` |
| `question` | `clarification_changed` to `pending` | critical | any other status, once no question of the story is pending |
| `chat_reply` (`chat_reply:CHS-x`, a conversation's) | `chat_turn_changed` `finished` in any conversation, a project chat's included, while it is still unread; action `hashd chat session show <session>` | critical | its read mark moving, a send in it, or its deletion |
| `arc_decision` | `arc_proposal_awaiting_decision` | critical | a `story_changed` the Arc proposal's phase writer records (`arc_proposal_move`): every move of the proposal, a decision included |
| `forge_merge` | `story_changed` the archive records closing the story `closed_by_person` on a person's merge on the forge (`forge_merge_closure`); once per merge, since the transition lands once; action `hashd show <story>` | normal | nothing; it expires |
| `review` | `state_changed` into `awaiting_human_review` | critical | `state_changed` out of it |
| `gate_age:<gate>` (`gate_age:<gate>:STORY-x`, one per story and gate) | a recorded gate-age crossing whose reminder is due, written by the housekeeping sweep until its write succeeds (Gate age), raised only while its occurrence is open, titled by the event (story, gate, level and wait); action `hashd approve <story>` for `draft`, `hashd answer show <story>` for `question`, `hashd show <story>` for the other gates; no automation condition. Each crossing replaces the key's row: red ends amber's row as cleared and inserts a new row, never merging into it | critical | the first housekeeping sweep after the item leaves the gate (its occurrence closed, or its story deleted) or re-enters it as a fresh occurrence, whose own crossings then raise anew; and red's raise, replacing amber |
| `engine:degraded` (system) | `engine_degraded` | critical | `engine_recovered` |
| `harness_release` (`harness_release:harness:"{agent}":"{release}"`, system; one per agent and exact `latest_version`, server-wide) | each committed runner setup observation, server startup, a successful write or reset of `upgrade.auto_harnesses`, a promotion to admin, and an invited user's activation (setup key, join link or company sign-in) reconciles the notices from every unrevoked runner's stored report, the local runner's and disconnected runners' included, with no check-in needed, while `upgrade.auto_harnesses` is off (on, it changes nothing: suppression is neither resolution nor erasure of recipient history). A release any conclusive reading names as the newest published one, or whose notice stands, is a candidate; every installed tool of the agent is measured against it by its installed version, so a retained report naming an older release counts, and one older installation raises it. An installation whose version cannot be compared (and whose own reading does not name that release), or a report that observed no agent tools, raises nothing but keeps the agent's standing notices and is listed in them as uncertain; consent given while a reconcile runs is read again in each write. The message lists every installation whole: runner, machine, installed version, observation time, whether the connected runner confirmed it or it is the last known report, the update the runner read offers or hashd's refusal with its reasons and help, and the declaration's manual command; action `hashd runner tool update --all` when any update is offered, else `hashd runner list`. A recipient holding the key's active row or a person's retained dismissal gets no new row: active rows are rewritten in place without another delivery or count; a row a clear ended does not count, so a release outstanding again notifies again, as it does once retention prunes a dismissal: a missing row reads as never notified, and the next reconcile delivers from the reports still stored. Lost evidence differs: once a later report overwrote the reading and no notice of the release stands, only a fresh conclusive observation raises it | critical | the reconcile, only when no installation is older than that release or uncertain: each updated to it or later, the tool missing, or its runner revoked or removed |
| `credential_expiry` (`credential_expiry:account:{owner}:"forge":"{key}"`, `credential_expiry:account:{owner}:"connector:{connector}":"{destination}"`, or `account:project:"{project}":...` for a project's account, in that project; one per credential) | the housekeeping sweep, for a stored forge token or connector account whose learned expiry reads close to expiry or expired (Credential expiry notices, docs/ARCHITECTURE.md): once per registration and crossing, a first sweep after expiry raising expiry alone; titled and worded as `hashd status`'s warning, whole; action the command that replaces it (`--type` for a self-hosted forge), or for a project's account `hashd connector <connector> configure --project <project>`, which shows where the project points it now. Expiry merges into a standing advance warning, updating it without another delivery, and after a dismissal raises a row of its own; a dismissed crossing is never raised again | critical | the commit that replaces or removes the credential or changes its sign-in method, or removes its user or project, in that commit's own transaction |

Each row names its title and message from the event and the command to act,
the event Diagnostic's first next step or the kind's own (answer, show, log,
doctor). A merge keeps the row's first visibility and moves only its poll
cursor. Expiry and a person's dismissal do not end the condition an automation acts on: the sweep keeps handing that condition to the engine until
a clear ends it on every row of the key.

**Dismissal.** A person dismisses one row (`POST /alerts/{id}/dismiss`) or all
of theirs (`POST /alerts/dismiss`, which names no rows, so it takes whatever is
active when it runs); who, where and when are recorded. A clear is the same
update by `system`.

**Delivery.** `GET /alerts?since=<the previous poll's now>` serves the rows that
became visible or were dismissed since then, or only the active ones for an empty
since, and an `alert_dismissed` frame goes to the recipient's streams. A client
that shows an alert and lets it run out dismisses nothing; an alert ends by its
clear, its expiry or a person's dismissal. The desktop, the Telegram bot and
Slack each send a new row once, and Slack alone marks how it ended, off the
sweep's own path. Good news (merged, implemented, approved) raises no alert. The
housekeeping sweep prunes rows dismissed or expired more than 90 days ago, and
keeps a row until its Slack message reference is consumed.

`GET /alerts?history=true` reads every retained row that has ended, whatever
its age within that 90-day prune, with how it first ended in `end`: a row
whose expiry came no later than any dismissal ended `expired` at its expiry
(the system dismissal a later raise stamps at the expiry, and a dismissal or
clear after expiry, change nothing); otherwise a clear (`dismissed_via`
`system`) ended it `cleared`, or a person's dismissal ended it `dismissed`
with their `by` and `via`. A row whose first end is before it became visible
is left out, as the poll never served it. Rows come newest end first, then
highest id, each with its recorded message and action. The read is authorized as the active read is: the viewer's own
rows, of projects they can see now, so a lost project grant drops its rows on
the next read, and a system row is served only to its own recipient. It
writes nothing, and `end` is null on a poll. A history read cannot carry a since: one is refused (`alerts.history_since`).

#### Gate age

How long an item has waited at a human gate is a server fact, recorded as
gate occurrences (`gate_occurrences`, rules in `server/internal/gateage`),
never derived from alerts, which can be dismissed or pruned. An occurrence is
keyed to the story identity, so a workstream's gates are recorded under its
story. The writer that moves the state opens or closes it in the same
transaction as the status write: `fsm.TransitionStory`,
`fsm.TransitionWorkstream` in every form, and the status writes outside them
that can enter or leave a covered stage (a story created straight into
`draft` by a clone or a split, the PR link from `create_pr`, the
post-completion reject's FIX append, the PR-reopen restoration, the merge
reconcile that forces `merged`, and `hashd workstream remove`).

Each per-project housekeeping sweep records the aging crossings of the
project's open occurrences against the `gate_aging` thresholds, read on every
sweep so a changed setting applies on the next one. An open occurrence whose
age has reached a level not yet recorded on it gets that level's time on its
row (`amber_crossed_at_ns`, `red_crossed_at_ns`) and one story-linked
`gate_age_crossed` timeline event naming the story, gate, level and wait, its
data carrying `gate`, `level`, `wait_seconds` and `occurrence_id`, in one
write, published after commit, whether or not alerts can be written. The
sweep then writes the reminder of each recorded crossing later than the
occurrence's `reminder_written_at_ns`, oldest first, and moves that mark only
once the alert write succeeds, so a reminder lost to a restart or a failed
write is written by a later sweep, and escalation to red writes an unwritten
amber reminder first. The alert write leaves a receipt for the crossing
(`gate_age_reminder_receipts`, system database) in its own transaction,
dropped once the occurrence's mark moves, so a retry of a crossing already
written writes nothing again, and a dismissed reminder stays dismissed even
once alert pruning removed it. Each
level is recorded at most once per occurrence. An occurrence first seen past
red records only red, and never amber afterwards, even if changed thresholds
later read its age amber.
Before it records crossings, the sweep clears each active `gate_age:<gate>`
reminder of the project whose story and gate has no open occurrence, or whose
open occurrence has written no reminder of its own (the item left and
re-entered the gate, so the reminder is the left occurrence's). No closing writer publishes a frame the alert could
clear on, so a left gate's reminder ends within one sweep interval, and no
crossing is recorded for a gate the item has left. Both steps work from one
read of the open occurrences; the sweep reads only those and the active
reminders, never the events table or closed occurrences.

| gate | starts | ends |
|---|---|---|
| `draft` | the story enters `draft` | the story leaves `draft` |
| `awaiting_human_review` | the workstream enters `awaiting_human_review`: the `review` alert's raise (a `pr_closed` entry too, whose alert the PR watch raises instead) | the workstream leaves it: the `review` alert's clear; or it is removed |
| `final_review_with_concerns` | the workstream enters `final_review_with_concerns` | the workstream leaves it, or is removed |
| `question` | the first of the story's questions goes pending: the `question` alert's raise. Its own questions and those raised on its workstream count; a verdict-gate record takes no answer and counts as none | none is pending: the `question` alert's clear. Answered, superseded or cancelled questions, and the questions a workstream's deletion takes with it, leave pending. A story that ends (implemented, closed_by_person, abandoned) supersedes every question of it still pending, its own and its workstream's, in the end's own transition |
| `arc_decision` | an Arc proposal records its `arc_proposal_awaiting_decision` marker: the `arc_decision` alert's raise. A generation already marked records nothing again | the proposal's next move (`arc_proposal_move`): the `arc_decision` alert's clear. A proposal back at ready and marked again opens a fresh occurrence |
| `ready_to_merge` | the workstream is at `ready_to_merge` with no final review and no merge queued or running: final review's `run_complete` with verdict `ready_to_merge` (written with that row), or a merge that ends leaving it there (`merge_aborted`, or the merge's execution claim cleared, released or retired), or a rebase admitted from it returning there (`rebase_return_ready_to_merge`, landed, refused or cancelled). Entering the stage otherwise does not start it: hashd's final review runs there | a merge or a final-review run is dispatched there (the claim write made before its start is sent), or the workstream leaves the stage (`start_merge` included), or is removed |

The `question` gate is kept by the clarification writers, in the same
write as each insert or status change: they recount the story's pending
questions, open the occurrence when one is pending and none is open, and
close it when none is. A later question keeps the open occurrence's start.

The `arc_decision` gate is kept by the Arc proposal writers: the write that
records the marker opens it, and every move of the proposal, a phase change or
a story transition, closes it in the same write.

Claim-side writes for `ready_to_merge` happen in the same transaction as the
claim write. The write that names a merge or run workflow before its start is
sent closes it, so a start whose response is lost still counts as running, and
records on the claim whether it closed an open wait. A run that completes
before its start is confirmed opens it at its `run_complete`.

A merge's claim ending with the workstream still at `ready_to_merge` opens it.
A run's claim ending does not: a final review that failed is not a human wait.
The exception is a run that never ran -- its start refused, or never landed --
whose dispatch closed an open wait: that wait resumes. An occurrence already
open keeps its start.

A merge admission undone after a failed dispatch whose start was sent opens
nothing, since the merge may still be queued or running. Its request keeps the
merge's claim. Once the settlement budget has passed and the engine shows no
run of the claim's workflow open, housekeeping retires the claim and decides
the gate in the same write: a merge opens the wait, and a run resumes it only
if it never ran. The same sweep settles a re-run whose start never landed. A
request that replaces such a claim before the sweep, its owner already ended,
settles it the same way in the write that replaces it.

One occurrence of a gate is open per story at a time: a same-stage trigger, a
repeated transition or a restart keeps its start, and leaving and re-entering
the gate opens a fresh occurrence with a new start. Occurrences go with their
story.

#### Status is derived

Runtime status is computed on read from the current stage, run records, runner
markers and workflow liveness; it is not stored as a column. A dead subprocess
alone does not establish an orphan: its workflow may still own an activity retry.
The [status derivation above](#status) defines when a closed execution and its
remaining evidence report `interrupted`.

The canonical compute function lives Go-server-side (in the workstream serializer); clients consume the derived field from the REST payload rather than recomputing it.

#### Cancellation and interrupted execution

`interrupted` identifies execution that disappeared without the expected completion
evidence. Cancellation records deliberate termination of a workflow and is not a
separate workstream runtime-status value. The shipped `hashd cancel` abandons a
queued story and cancels its planning workflow, or stops the planner call
drafting or editing a story and puts the story back (see
[Story Lifecycle](#story-lifecycle)); it does not stop a running workstream.
Workstream close and recovery have their own cancellation and confirmed-closure
rules under [Operator Verbs](#operator-verbs).

#### Run start

`run_started` fires once per run id, at the first landed claim that writes it, decided from the events record. `runflow.RegisterRunner` sets `runner_run_id` and the cycle's `runner_claim_token` with `runner_stage` cleared, checks for an existing `run_started` row for the workstream and run id, and records one only when none exists -- claim and row commit in one `BEGIN IMMEDIATE` transaction, so racing or retried claims find the committed row. A claim that lands on no row, is refused (see [the busy guard](#the-busy-guard-structural-verb-lock)) or fails its transaction records nothing, and the next landed claim for that run id records the start. Claims are not stages: no claim stamps `runner_stage` or emits `stage_changed`.

A release before `run_started` recorded the claim as `stage_changed` with stage `starting`, the run id and no state. That row counts as the same run's start, for both the claim check and the error-return lookup (`RunStartedRecorded`), so a run crossing the upgrade -- parked at a gate, or between cycles -- records no second start. Existing rows are read as they are; none is rewritten or backfilled.

These are not run boundaries: a later cycle's claim or a continue-as-new re-begin reusing the run id, the human-gate continuation claim, the pre-dispatch recovery claims in `server/internal/api/startup_resume.go` (the run they dispatch records its start at its own first claim), and deregistrations. A fresh run claims before provisioning; a red baseline or provisioning failure therefore releases and closes that run before any cycle starts.

#### Run close

The outcome event is the only thing that closes a run. Deregistration, a cleared `runner_stage` and a departing substage's `stopped` event are not closes. A cycle-originated terminal is notified once, by the cycle's finish choke (`RunnerNotifyRunOutcome`). A cycle whose release stood down, because another run holds the workstream's claim or another owner's stamp sits on an unclaimed row, writes its own run row and notifies nothing, and the run ends there: no park, next cycle, human gate or all-complete leg. Every outcome the outer run workflow emits goes through its per-execution closer (`runCloser` in `server/internal/temporal/workflows/runner_outer.go`). The closer records that a closing outcome was routed -- whether or not the best-effort emit activity succeeded -- and also records a cycle child's status its finish choke already notified (failed, blocked, interrupted, `changes_requested`) and a merge-gate verdict its activity already notified. Those pass-throughs schedule no emit of their own (except the exit-state failure row below, on a history before its version). Every outcome row and frame carries the run id of the run it closes, which is what matches it to that run's `run_started`. The record is read once, by the close deferred over the workflow's error returns: once the closer is closed, a later cancellation or error adds nothing. `TestOuterRunClosingExitsEmitExactlyOneOutcome` pins exactly one outcome emit per run for each exit below.

A placed run's release and outcome carry its execution chain (workflow ID and first execution run ID), the identity recorded by `run_started`. An outcome after release remains authorized by that newest run-start record; a newer run or another held claim refuses it. Stage failures with an occurrence and commits with a publication receipt retain those fences. No missing claim is treated as permission. Unexpected error returns after the start release on the existing disconnected cleanup context before reporting (version `run-error-return-releases-claim`); a superseded release reports nothing over the new owner. Forced stops retain custody while a writer may still run.

| Exit | Emitted by | Outcome event |
|------|------------|---------------|
| Red baseline (parsed failures or unparsed output) | provision records the verdict; outer releases its claim, then notifies `blocked`, `baseline_tests` | `blocked` |
| Provision failure before a cycle exists | provision records its failure; outer releases and notifies on the same execution chain or occurrence | `run_failed` |
| Cycle failed at any stage, including a gate re-entry | cycle finish choke | `run_failed` |
| Cycle blocked, including the blocked-CLQ marker exit | cycle finish choke | `blocked` |
| Cycle interrupted (implement or review) | cycle finish choke, with the interrupted stage and microcommit | `run_interrupted` |
| Replayed cycle result `changes_requested` (recorded by earlier builds) | that cycle's finish choke | `review_needed` |
| Review gate: decide, park or resume error | outer notify, `human_review` | `run_failed` |
| Agent-stop gate: park or resume error | outer notify, `human_review` | `run_failed` |
| Unsupported gate action, either gate | outer notify | `blocked` |
| Merge-gate activity, entry or post-gate dirty-check, or merge-ready reconcile error | outer notify, `merge_gate`, after the run row is patched `failed` at `merge_gate` (version `merge-gate-failure-run-row`) | `run_failed` |
| Merge-gate exit-state failure after a blocked / conflict / verify-failed verdict (version `merge-gate-exit-failure`) | the `RunnerMergeGate` activity's `blocked` for the verdict, `merge_gate`; a history before version `merge-gate-exit-failure-keeps-gate-outcome` also emitted an outer `run_failed` and replays both | `blocked` |
| Unabsorbable dirt after the merge gate | `RunnerEmitBlocked`, `merge_gate` | `blocked` |
| Merge-gate entry block on dirt the heal cannot absorb (version `blocked-exit-outcome`) | `RunnerEmitBlocked`, `merge_gate`, the entry-dirt reason | `blocked` |
| Merge gate blocked / conflict / verify-failed | the `RunnerMergeGate` activity, before it returns the verdict (the rebase leg's emit in `HandleRebase`, the others' in `emitMergeGateBlocked`), `merge_gate` | `blocked` |
| Gate re-entry child returning `stop_human_gate`, mapped to a blocked run (version `blocked-exit-outcome`) | `RunnerEmitBlocked`, the child's failed stage, the stop's title (its body when untitled) | `blocked` |
| Gate re-entry child returning `all_complete` -- the operator skipped the parked micro-commit, the last undone one, before approving (version `gate-reentry-all-complete-leg`) | the all-complete leg, as for a cycle returning `all_complete`: the merge gate and final review rows here; a history before that version returned `all_complete` with no outcome and replays that way | per that leg's row |
| External merge (PR already merged) | `RunnerEmitRunComplete`, status `merged` | `run_complete` |
| Final review approve | `RunnerEmitRunComplete`, status `ready_to_merge`; from version `review-before-merge-gate-verify`, only after the merge gate's verify phase passed and the approval is current for the verified branch; from version `final-review-before-merge-gate`, only after the gate's prepare and verify phases, both run after the approval, passed and the approval is current | `run_complete` |
| `--once` stop after a passed cycle (version `once-stop-run-complete`) | `RunnerEmitRunComplete`, status `--once: stopped after one micro-commit cycle` | `run_complete` |
| `--once` stop after a passed gate re-entry, auto-continue or approve (version `once-stop-run-complete`) | `RunnerEmitRunComplete`, status `--once: stopped after one micro-commit cycle` | `run_complete` |
| `--once` stop after merge-gate fixes (version `once-stop-run-complete`) | `RunnerEmitRunComplete`, status `--once: stopped after one micro-commit cycle`, after the run row is patched `passed` and the `merge_gate` stamp is cleared (a looping run keeps both for its next cycle) | `run_complete` |
| Final review concerns verdict; error verdict on a history before version `final-review-durable-failure` | `RunnerEmitReviewNeeded` | `review_needed` |
| Final review failure: error verdict or activity error | `RunnerNotifyRunOutcome` on the leg's cleanup context (outer notify on a history before version `final-review-durable-failure`), `final_review` | `run_failed` |
| Final review concerns-activity error | outer notify, `final_review` | `run_failed` |
| Cancel while parked at the review gate (version `started-run-cancel-error-close`) | `RunnerEmitRunCancelled`, `parked_at` `human_review`; the workflow still returns its `CanceledError` | `run_cancelled` |
| Cancel while parked at the agent-stop gate (version `started-run-cancel-error-close`) | `RunnerEmitRunCancelled`, `parked_at` `agent_stop`; the workflow still returns its `CanceledError` | `run_cancelled` |
| Any outer exit above whose outcome is routed on a cancelled workflow context -- an outer-leg activity, such as the merge gate, failing on the cancellation (version `started-run-cancel-error-close`) | `RunnerEmitRunCancelled` in place of that outcome, `parked_at` empty | `run_cancelled` |
| Cycle cancelled during a stage, ending at a terminal status (version `started-run-cancel-error-close`; from version `agent-stage-waits-for-cancel`, a stage that does not wait for its cancellation -- preflight, select, clarification check, concern triage, adjudicate, commit -- or an escalation exit) | cycle finish choke, `RunnerEmitRunCancelled` in place of its notify, `parked_at` empty; the run's write and release stay on the cancelled context, so the claim is left for the housekeeping sweep | `run_cancelled` |
| Cancel during an agent stage -- breakdown, implement, test, review, partial breakdown or final review -- once the stage has ended, whether on the cancellation, another error or a result that came back after the cancel (version `agent-stage-waits-for-cancel`) | the cancelled exit, on a context the cancel does not reach: the run row `interrupted` at the stage, with the operator-cancel title as its reason; the run's keyed release (`RunnerFinishRun`, the cycle's with `Cycle`, the outer leg's for final review), where a release refused as another run's stands down with no outcome; then `RunnerEmitRunCancelled` naming the stage, with the operator-cancel diagnostic. No further stage, cycle, retry, gate or final-review routing starts | `run_cancelled` |
| Forced cancel (`force-cancel` after the cancel) while an agent stage above is running (version `agent-stage-waits-for-cancel`) | the forced exit, at once, with the stage's activity left pending: on a context the cancel does not reach, the run row `interrupted` at the stage with the forced-interrupt title as its reason, then `RunnerEmitRunCancelled` naming the stage with `Forced` and the forced-interrupt diagnostic. No `RunnerFinishRun`: the claim and stamp are left for the housekeeping sweep | `run_cancelled` |
| Error return after the run started: a cycle child returning an error at the cycle, gate re-entry or approve site (a `RunnerBeginRun` failure after the claim, a `RunnerLoadCycleContext` failure), or a provision error in a continued-as-new execution (version `started-run-cancel-error-close`) | the close deferred over the workflow, only when `RunnerRunStarted` finds the run's start (its `run_started` row, or a pre-upgrade `starting` row): `RunnerEmitRunCancelled` for a cancellation, `parked_at` empty; otherwise `RunnerNotifyRunOutcome`, status `failed`, the error text, stage `provision` for a provision error and none for a cycle child; the error is returned | `run_cancelled` / `run_failed` |

A merge-gate failure after the cycle has persisted `all_complete`, or after the gate's `passed` patch, replaces that outcome in the current run state: a timeline event alone is not the current failure state. The patch carries the `run_failed` reason and runs on the leg's cleanup context; a write that still fails is named in the `run_failed` reason. A history before `merge-gate-failure-run-row` leaves the row as the leg last wrote it.

Every `run_cancelled` above is emitted on a context disconnected from the workflow's, so it lands although the workflow context is cancelled. A cancel during an agent stage writes the run row and runs the keyed release on a disconnected context as well.

From the same version the outer workflow waits for the `RunnerMergeGate` activity to finish after a cancel request instead of resolving it as cancelled at once. The gate emits its own `blocked` before it returns a blocked / conflict / verify-failed verdict and keeps running until a heartbeat delivers the cancellation, so a verdict reached in that window comes back and closes the run through the gate row above; `run_cancelled` closes it only when the gate stops on the cancellation. `TestMergeGateCancellationKeepsTheGateOutcome` pins both on the real server.

From version `agent-stage-waits-for-cancel` the agent-stage legs are waited for in the same way: the cycle's implement, test, review, breakdown and partial breakdown activities and the outer workflow's final review keep their future pending after a cancel request until the activity has ended, and the outer workflow waits for its cycle child to close. A cancelled body stops at its next heartbeat, so `run:{project}:{ws}` stays open, and a second dispatch of it fails as already started, until the stage's work has stopped; a plain cancel of a run answers that it finishes when its running stage stops. Concern triage and adjudicate are not waited for. `TestRunCancellationWaitsForTheRunningAgentStage` pins the implement case on the real server.

`POST /flow-runs/{id}/cancel` with `{"force": true}` on `run:{project}:{ws}` cancels the run and then sends it `force-cancel`, as for a merge or resolve. From the same version the signal ends those waits: the outer workflow forwards it to the cycle child it is waiting on, by that exact execution, and waits only for the child to close; a cycle waiting on an agent stage, or the outer workflow waiting on final review, takes the forced exit above and closes at once. The run closes, and a new run can be dispatched, while the stage's body may keep running, and writing, until its next heartbeat delivers the cancel. The forced exit runs no release, so the runner claim and stamp are left for the housekeeping sweep. A force that reaches the run anywhere else -- a stage that does not wait for its cancellation, the commit, the merge gate, a gate park -- changes nothing, and the run stops as on a plain cancel. `TestRunForcedCancellationClosesWithoutTheAgentStage` pins the implement case on the real server.

The wait reaches `hashd close`, `hashd workstream remove`, replan and reset, which cancel the run and do nothing destructive until it is confirmed closed. A run inside its merge gate or a waited agent stage closes only once that activity has heard of the cancellation at a heartbeat and stopped, so those commands wait for it within the `dispatch_rpc` bound (130s). The CLI's mutations wait longer than that; a client that gives up first (the Python and web clients, at 120s) ends the wait with the request. Either way an unconfirmed close changes nothing -- workstream, records and worktree stay as they were -- and the refusal reports only what the handler observed, naming the command to re-run with its id, `--project` and the flags that shaped the request -- a close's `--keep-branch`, its `--no-changes` or a story close's `--ref` (shell-quoted), and its shell-quoted `--reason`, an abandonment's included; a replan's shell-quoted `--feedback` -- never adding a confirmation the operator did not give. A run still stopping means a read-back after the cancel answered that the run was running: the cancellation is already requested and the same command succeeds once the run has stopped. A read-back that failed or never answered, a cancel request that ended before temporal answered it (so a cancel may already be pending), and a cancel that never reached the run all point at the sidecar check first.

**Abandoning a story.** An abandonment through the close (`hashd close <story>`, with or without its options) first runs the close's checks that change nothing: FSM eligibility, an Arc's refusal, the mid-merge refusal, a workstream still starting, a restart hold, saved human edits, an open checkout operation and the confirmation a rebase that cannot be undone asks for (answered with `-y`/`--force`). A close refused there leaves the story as it was. Uncommitted or untracked changes in the story's checkout are never a refusal: the close removes the checkout forced, reading the changed paths under the same hold just before the removal, and once the removal succeeds names every one in its answer's warnings and in a `close.discarded` warning on the story's record. The workstream close (`POST /workstreams/{id}/close`) and a re-run that finishes a closed workstream's teardown do the same. An admitted abandonment moves the story to `abandoning` (`begin_abandon`) before anything else, and from there: it terminates the story's and its workstream's workflows (planning, plan split, criterion return; run, merge, resolve, add-commit, story rebase), kills their in-process stages on the server and kill-stops every started runner attempt on its runner, all at once and with no grace or timer; deletes the terminated runs' hold acknowledgements; closes the workstream as a close does, discarding its checkout's unfinished work, its implementer session, implementation checkpoint and runner claim, and its stage inputs on the runner that holds the checkout; removes every active agent registration of the story and its workstream; discards the story's delivery inputs on the server (STORY-0749's `inputs/` in its planning and run directories); and only then moves the story `abandoning` -> `abandoned` and announces it. Transcripts, usage, requirements, decisions, lifecycle evidence and stored references stay. A step that fails -- a kill, a termination, an unreachable runner, a checkout the teardown keeps, a registration removal or a discard -- leaves the story `abandoning`, records the failure on its timeline and answers with that step's Diagnostic; re-running the same close asks the holds again and finishes the remaining steps, without repeating the Arc and rebase checks it passed. An unconfirmed workflow closure is no longer a refusal before the close: termination is a step of the abandonment. While a story is `abandoning` or `abandoned`, the story FSM admits no transition but `abandon`, and the workstream refuses every transition but its close, every execution admission but the close's and every agent registration; the only verb offered is the close. A cancel or an edit-gate abandonment keeps its direct edge to `abandoned`.

**Process containment.** Where `systemd-run --user --scope` works (probed once at startup on the server and on each runner: Linux, `XDG_RUNTIME_DIR` set), every stage launch runs in its own transient scope unit, `hashd-<digest>-<pid>-<n>.scope`, the digest a fixed-length sha256 of the ops root and the launch's owner: the story or workstream on the server, the attempt on a runner. The kernel cgroup holds the agent and every process it starts, including ones that leave its process group or session. Abandonment kills an owner by first killing each of its live launches' process groups and then all of its scopes with one `systemctl --user kill --signal=SIGKILL hashd-<digest>-*.scope`; in that order a launch either never ran its command or left every child in its scope, since `systemd-run` registers the scope before it runs the command. A pattern that matches nothing succeeds, and scopes run with `--collect`, so nothing stays loaded. Without a user systemd manager, launches keep their own process group (`AttrDieWithParent`) and the group kill is the whole kill. The kill also cancels the owner's stage contexts and refuses its later launches until the story is recorded abandoned; from then the refused registration stops a late launch. The shared hashd process is never signalled. The build, test and hook commands of a runner attempt run under the attempt's owner and are killed with it. hashd's own git and scanner calls inside an attempt are not contained one by one: cancelling the attempt's context ends them. A process that a build, test or hook command leaves running is killed with the rest when the stage that ran the command ends; a hook cannot start something for a later stage to use.

On a merge-gate exit-state failure the timeline keeps the gate's first `blocked` outcome, with its full payload. The exit transition that fails afterwards is bookkeeping, not a second close: the run result reads failed at `merge_gate` carrying the transition error, and the workflow logs that error.

The `--once` rows are emitted only by the outer `--once` returns. A passed cycle in a looping run selects the next commit and emits nothing; `RunnerNotifyRunOutcome` stays silent for `passed`.

Closing predicate: every run-tagged `run_failed`, `blocked`, `run_interrupted`, `review_needed`, `run_complete` and `run_cancelled` row is written through one durable per-run predicate at the emitter's record path (`recordRunClosing` in `server/internal/eventbus/emit.go`, query `RecordRunClosingEvent`). The check and the insert are a single SQL statement keyed by `(workstream_id, run_id)`, so concurrent writers cannot both pass it. The closing set is those six types plus `run_closed_externally`, the external-closure outcome. A backstop outcome is a `run_closed_externally` row, or a closing row whose `actor` is `backstop`, which only a backstop-mode write sets. A backstop-mode write records only when the run has no closing row, so it yields to any outcome. A workflow-mode write -- every emitter above, and any writer that does not select backstop mode -- records as before unless the run already holds a backstop outcome, so it yields only to a backstop; two workflow-mode outcomes for one run both record, as they always did. A refused write inserts nothing, publishes nothing, is logged and returns success to its caller. A row with no run id closes no run and is recorded as before, so the untagged `review_needed` and `blocked` a park writes are unaffected; so is a resolve's `blocked`, tagged with the resolve's own run id, which never has a backstop outcome.

Housekeeping failsafe and the predicate: for an orphaned runner-owned stamp, the failsafe (`commitSubstageFailsafe` in `server/internal/api/housekeeping.go`) commits its whole record in one `BEGIN IMMEDIATE` transaction or none of it: the run row the stamp belongs to marked `failed` (`markLatestRunFailed`), `stage_timeout`, and a backstop-mode `run_failed` tagged with that run's id. When the predicate refuses that `run_failed` -- the run already holds a closing outcome -- the transaction rolls back, so the run row, `stage_timeout` and `run_failed` all stay as they were; the attempt counts as neither fired nor an error and publishes nothing. Any failed write rolls the record back too, and the next sweep retries it. Frames publish only after `COMMIT`. A committed failsafe is a backstop outcome, so the run's own later closing writes yield to it. The `stage_timeout`/`run_failed` precheck still short-circuits a stamp whose record is already there; past it, the predicate alone decides the `run_failed`. A mark that matches no run row tags nothing and closes no run, so it keeps the write-by-write path with untagged events. The flow-owned failsafe (provisioning and merging substages) commits through the same transaction; its `run_failed` is a workflow-mode write, so it yields only to a backstop outcome or `run_closed_externally`, and a refusal likewise rolls back the run row mark and `stage_timeout` and counts as not fired. A same-stage `run_failed` the precheck found is not written again, since the predicate would admit a second workflow-mode outcome.

External-closure outcome: `run_closed_externally` is the closing outcome for a run whose execution chain the engine closed outside workflow code. It is neither `run_failed` nor `run_cancelled`. `RecordRunClosedExternally` (`server/internal/eventbus/emit.go`) writes it inside its caller's transaction, through the predicate in backstop mode, and returns the post-commit publisher. Its kind is `Terminated` or `TimedOut`, and its content is `terminated outside workflow control` or `engine time limit reached`. The content says what the engine did. It never says the run failed, and it makes no claim about agents, stages, lost or kept work, or the workstream. The row's `data` keeps every value whole, with no clamping: `kind`, `run_id`, `workflow_id`, the recorded `first_execution_run_id`, the `closed_execution_run_id`, the engine `close_time`, and, for `Terminated` only, `terminate_reason` and `terminate_identity` verbatim. It also carries an optional `last_recorded_stage`, which is the last stage recorded for the workstream and not a claim about where the execution stopped. The outcome is not a standing current error, patches no runs row, and changes no stage, claim or `available_actions`.

Notify or quiet: in the same transaction the write reads the workstream's stage. When the workstream is already `merged`, `closed` or `closed_no_changes`, the outcome is recorded quietly (`notify` false). Any other stage notifies (`notify` true). The flag is stored in the row and carried on the frame, and the notification classifier (`server/internal/notify/classify.go`) decides from the frame alone. `notify` true selects the event for attention and raises an announcement titled with the content line; false raises none. The frame's `reason` is bounded like any ShortStr. A terminate reason longer than 500 characters rides as a notice naming the durable row (`hashd --project <p> show-prompt ev_<id>`), built by the same helper as the discovery-failure notice, so subscribers never drop the frame.

Boundary: exits before the run's first claim (provision failure, baseline block, a provision error in a first execution, and a first cycle whose `RunnerBeginRun` failed before claiming) never start a run, so there is nothing to close: the deferred close finds no `run_started` row. A continue-as-new carries the run into the next execution and closes nothing. Executions closed outside workflow code -- terminated, or past their execution timeout -- run no exit code, so the deferred close does not cover them; the housekeeping sweep's external-closure reconciliation (below) closes them when the engine gives conclusive evidence, and until then such a run reads `interrupted`, not completed.

Execution identity: a run's `run_started` row records, in its `data`, the engine identity of the outer `WorkstreamRunWorkflow` it executes in -- `workflow_id` (`run:{project}:{ws}`) and `first_execution_run_id`, the chain's first execution ID (`workflow.GetInfo(ctx).FirstRunID`), which the engine keeps across continue-as-new. The outer workflow reads both and hands them to every cycle child it starts, which forwards them to `RunnerBeginRun`; a cycle child's or activity's own identity is never recorded. The identity is written only in the claim transaction that records the start, and only when both values are present. `TestOuterCyclesBeginWithTheOuterExecutionIdentity` pins this.

External-closure reconciliation: every housekeeping sweep, after the active-agent-invocation reap and before the substage-timeout failsafe, runs `reconcileExternallyClosedRuns` (`server/internal/api/run_close_reconcile.go`). Its candidates are the project's `run_started` rows that recorded both identity values, whose workstream row still exists and is not linked to a story that is `closed_by_person` or `abandoned`, and whose run holds no closing outcome, newest start first. A workstream with no linked story keeps its runs as candidates. The runs of a `closed_by_person` or `abandoned` story are left alone: their chains are not read and no `run_closed_externally` is recorded for them. For each candidate it reads the engine's account of the recorded chain. The holder of the recorded workflow ID is the chain's latest link only when it reports the recorded first execution ID; otherwise the walk describes the recorded first execution and follows each link's close event -- a ContinuedAsNew successor, or a TimedOut one when the engine names it -- to the link with no successor. Only a latest link the engine closed `Terminated` or `TimedOut` is evidence: the pass records `run_closed_externally` in one `BEGIN IMMEDIATE` transaction through the predicate in backstop mode, with the terminate reason and identity from the close event, as a label only the newest runner substage (`runflow.IsRunnerSubstage`) recorded after the run's start and before the workstream's next one -- merge-flow, provisioning, resolve-progress and other stage rows in that window never name it -- and publishes after `COMMIT`. That window is read from the run's own events: its start by the run's id, the next start and the rows between by the workstream's story number, or by the workstream for a storyless workstream, so the read under the write lock grows with the run, never with the project's stage history. The holder's run claim (`runner_run_id`), `runtime_status`, runs rows, `engine_cleanup` rows and the age of any row or stamp are never evidence.

The evaluation fails alive. A running chain, a `Completed`, `Failed` or `Canceled` latest link, a ContinuedAsNew link whose successor is not visible, a NotFound anywhere in the walk, a lookup error, an inconsistent chain and the sweep's own bound running out all record nothing and leave the run as it was. Each evaluation has one verdict -- recorded, already closed (the predicate refused the write), not external, not found, or inconclusive -- and only an inconclusive one is logged and counted in the sweep's `errors`. One run's failure -- an unusable answer, an error the engine returns about that run's own execution, a failed write -- does not stop the others, but an unreachable engine (`Unavailable`, `DeadlineExceeded`, `ResourceExhausted` or `Canceled`, the errors the next run's lookup would meet too) or the sweep's bound running out stops the pass: the remaining runs wait for the next pass as one count, and the failsafe after the pass keeps the rest of the sweep's budget. A refused or failed write publishes nothing, and a later pass retries a failed one. The pass has no expiry, age or attempt limit and no tick of its own. It never deletes or rewrites rows, and makes no Git, agent, dispatch, signal, cancel or terminate call, no FSM transition, no claim or stamp change and no runs patch; a run it closes then refuses the failsafe's `run_failed` in the same sweep, leaving one closing account.

Close-time run-dir prune: a story closing to `implemented` or `abandoned` takes its workstreams' run directories with it, through the same pruner the sweep below calls (`pruneStoryRunDirs`). It runs after the closing transition has committed and the closing operation is done with the directories. An abandon through the close route prunes after `closeWorkstreamFully` has torn the workstream down and the route has released the project lifecycle lock. A cancel that abandons a queued story or its first draft prunes after releasing the lock and its admission, since a workstream can be linked to such a story. The generic story-transition route prunes beside its other post-commit effects. A merge closes its story inside the archive (`markStoryImplemented`), which still reads the directories, so `runMergeArchiveLocked` prunes after the archive succeeds, in one activity of its own (`MergePruneStoryRunDirs`, single attempt, short schedule-to-close bound, so an activity no worker picks up cannot hold the workflow open). That covers every merge route and the run workflow's external-merge leg. It names the calling execution by workflow ID and run ID, so that execution alone does not hold the directories: a replacement started under the same workflow ID still does. It is best-effort: a failure, a timeout or a skip for another workflow in flight is logged and never fails, undoes or delays the transition or the merge. The sweep below finishes what it leaves. A busy archive lock runs no archive and prunes nothing.

Scheduled housekeeping sign-in refresh: after the restart-hold check and before
MCP cleanup or project discovery, the tick runs the server-owned refresh action
once, even when the projects directory is missing. Each participant owns its
credential enumeration and renewal; Entra renews only expired cached access
tokens, rechecking expiry under the owner lock and retaining account, tenant
and resource scope. Account refusals reuse the account-wide refusal and alert
path. Infrastructure failures and incomplete sweeps report independent sign-in
refresh health, rather than a Temporal outage. The activity shares
`housekeepingSweepActivityOptions` and `timeouts.workflow.cleanup`, with
`MaximumAttempts: 1`; the next scheduled tick supplies the next attempt.
Refresh failure never prevents cleanup, discovery or later project sweeps.
The result's `sign_in_refresh` contains only fresh/refused/infrastructure-failure
counts and complete/skipped status. Infrastructure failures contribute to
`errors`, as does an incomplete attempt; a cancelled, timed-out or failed
health-delivery attempt cannot claim completion. A restart hold, unbound host,
or pre-change replay skips refresh without claiming completion. Detailed
credential evidence remains server-side; workflow warnings contain only safe
status and counts.

Closed-story run-dir sweep: every housekeeping sweep, after the substage-timeout failsafe, retires the run directories (`ops_dir/runs/<project>/<run_id>`) the close path left. Its candidates are the workstreams with `runs` rows of the project's `implemented` and `abandoned` stories (`ListClosedStoryWorkstreamsWithRuns`), stories that closed before run-dir pruning shipped included. One sweep visits at most `runDirSweepWorkstreams` (20) of them, oldest first, continuing after the last one the previous sweep visited and wrapping around (`runDirSweepWindow`); each goes to the same pruner the close paths call (`pruneStoryRunDirs`, `server/internal/api/run_dir_prune.go`), limited to that workstream, with no caller workflow. The rest wait for later sweeps. It decides by story state alone: no age, timestamp, setting or switch, and no workflow, timer or schedule of its own. Per run directory the pruner deletes every file but a transcript blob whose database row is shortened, the only full copy, which stays at its `blob_path`; it writes the run's `run_logs_retired` record before the first removal, so every read of the run reports the logs as no longer kept. It never touches a story still open, a closed story's workstream with a workflow in flight (or whose liveness cannot be read, which counts as in flight and as an error), a story-less workstream's runs, or a directory under `runs/<project>` that no run names (`planning`, `editing`, `skipped`). A directory already pruned holds nothing to remove, so a later sweep deletes and records nothing. The sweep reports `run_dirs_deleted` and `run_dir_errors`; the errors are counted in its `errors` too, and the tick (`HousekeepingResult`) sums both across projects.

Archived transcript expiry: with `retention.archived_transcript_days` (system or project, default 0) set to N > 0, every housekeeping sweep, before it collects unreferenced story evidence, deletes the transcripts of the project's terminal stories that ended (`ended_at_ns`) more than N days ago (`expireArchivedTranscripts`, `server/internal/api/transcript_expiry.go`). 0 or unset skips the leg; an invalid value is logged, counted in `errors`, and expires nothing. A story whose end is unknown never expires. A story's expired rows are those recorded under it or, when a row names no story, in a run of its workstream, except a row a lineage capture links (`intent_capture_links`) and a row another story cites through `story_evidence_uses` until that story ends and releases the citation, after which a later sweep expires it. One sweep visits at most `runDirSweepWorkstreams` (20) such stories, continuing after the last one the previous sweep visited. Per story it holds the run-dir pruner's project lifecycle lock and admission gate, re-checks that the story is terminal and ended before the cutoff, and skips the story while any of its workstreams has a workflow in flight (an unreadable liveness counts as in flight and as an error). It deletes the rows in one write under the same re-checked condition, so a story reopened in between keeps its rows, and only after that write commits removes their blobs, in a run directory or `<projectDir>/transcripts/`; a write that rolls back leaves every row with its blob. A blob whose removal fails after the commit is logged and counted in `errors` and stays on disk with no row naming it; no later sweep retries it. Unlike the run-dir leg it keeps no shortened blob or row. The rows' story-evidence references go with them and the same sweep collects the files. Story, workstream, run, event, lineage and cost records stay. An expired story's transcript reads return the rows that remain, with no expiry fact. Story-less rows (project chat, discovery) and the shared planning stage logs under `<projectDir>/runs/<family>/` never expire. The sweep reports `transcripts_expired`, summed across projects by the tick.

#### Milestone rows

Beside each run's start and close, the timeline records what happened to each micro-commit and to the branch, written by the producer that holds the fact. A row about a micro-commit opens with its recorded id and a colon, and carries the same id in its `microcommit_id` column. Only `commit_landed` says a micro-commit was committed: a plan entry marked done by a skip records `microcommit_skipped`, and a refused attempt its `run_failed`. A stage the operator cancels closes its run with `run_cancelled`, which names no micro-commit; its run id is shared by every cycle of that run, so the cancelled attempt is the one the run's latest implement start row before it names. Apart from the FSM's transition into `merged`, only `merge_landed` says the branch landed: an approving final review and a PR publication say what they did. For forge merges, the transition precedes archive; `merge_landed` follows `Archive: started` and the credentialed target fetch. A replayed outcome records nothing twice -- the commit stage's recovery leg finds its row by micro-commit and SHA, and a workstream already merged or archived records no second landing or archive. A row with no bus type of its own wakes a client holding the timeline open with the `timeline_entry` frame, and the client re-reads the events REST read.

| Row | Producer | Identity carried | Live frame |
|-----|----------|------------------|------------|
| `stage_changed` | `server/internal/api/agent_invocations.go`, from the implement launch's start registration | micro-commit id and title | `stage_changed` |
| `commit_landed` | `server/internal/runflow/commitstage.go` | micro-commit id and title, short SHA; the full SHA in `data.commit_sha` | `timeline_entry` |
| `microcommit_skipped` | `server/internal/runflow/implementdriver.go` (auto-skip), `server/internal/api/mutations_state.go` (`hashd skip`) | micro-commit id, the recorded reason | `timeline_entry` |
| `run_cancelled` | `server/internal/temporal/workflows/runner_stages.go` (`RunnerEmitRunCancelled`), when the cycle's stage is cancelled | run id only | `run_cancelled` |
| `run_failed` | `server/internal/runflow/notifyoutcome.go` | micro-commit id, stage, reason when the run recorded one | `run_failed` |
| `microcommit_added` | `server/internal/api/mutations.go` (reject), `server/internal/reqs/add_commit.go` (add-commit), `server/internal/runflow/mergegate_recovery.go` (merge-gate FIX) | added id, the title where the producer has one, where the work came from | `timeline_entry` |
| `final_review_started` | `server/internal/stages/review/final_review.go` | run id | `timeline_entry` |
| `final_review_outcome` | `server/internal/stages/review/final_review.go` | verdict, decision, finding count, whether a human decides; for a measured delta round, prompt mode, size and limit, and its content says when the touched files were listed rather than embedded | `timeline_entry` |
| `pr_publication` | `server/internal/mergeflow/pr_create.go`, `server/internal/mergeflow/pr_push.go` | operation, branch, base, PR, landed head, outcome; on a push stopped before git push ran, the base rebase result | `timeline_entry` |
| `merge_started` | `server/internal/mergeflow/begin.go`, `server/internal/mergeflow/pr_workflow.go` | branch, target branch, merge mode | `timeline_entry` |
| `merge_landed` | local merges: `server/internal/mergeflow/reconcile.go`; forge merges: `archiveState.completeLanding` in `server/internal/mergeflow/archive_workspace.go`, through `stageApprovedLanding` | branch, target branch, merge mode, PR, merge commit, merge message; the landed change hash (or why it was not computed), the final review compared with and its recorded hash, and the outcome: `match`, `differ`, `no_reviewed_hash` or `landed_not_computed`. A record only: a mismatch blocks nothing | `timeline_entry` |
| `archive` | `server/internal/mergeflow/archive.go` | started or completed | `timeline_entry` |

A worked example, one PR-mode workstream: PARSER-002 found already done; PARSER-003 cancelled mid-implement, retried by the next run, refused by the pre-commit hook and skipped by the operator; the final review rejecting, then the operator's `hashd reject` appending the FIX. `TestMilestoneSequenceReachesEveryRead` (`server/internal/e2e/milestone_e2e_test.go`) drives the real producers over exactly this sequence and reads it back through the events reads, `hashd log`, the SSE frame and the web feeds.

```
stage_changed         COMMIT-PARSER-001: Parse the input -- Stage implement: started
commit_landed         COMMIT-PARSER-001: Parse the input -- Committed a11ce001
stage_changed         COMMIT-PARSER-002: Normalize line endings -- Stage implement: started
microcommit_skipped   COMMIT-PARSER-002: Skipped, nothing committed: line endings were normalized by COMMIT-PARSER-001
stage_changed         COMMIT-PARSER-003: Reject empty input -- Stage implement: started
run_cancelled         Run cancelled
stage_changed         COMMIT-PARSER-003: Reject empty input -- Stage implement: started
run_failed            COMMIT-PARSER-003: failed at commit
microcommit_skipped   COMMIT-PARSER-003: Skipped, nothing committed: the pre-commit hook refuses it; the review fix covers it
final_review_started  Final review started
final_review_outcome  Final review rejected (request_changes): 1 finding
microcommit_added     COMMIT-PARSER-FIX-001: Added to plan from selected findings and operator guidance
stage_changed         COMMIT-PARSER-FIX-001: Address review feedback -- Stage implement: started
commit_landed         COMMIT-PARSER-FIX-001: Address review feedback -- Committed facade01
final_review_started  Final review started
final_review_outcome  Final review approved: 0 findings
pr_publication        PR create: PR #7 created (parser -> main, https://forge.example/acme/demo/pull/7, head facade01)
merge_started         Merge started: parser -> main (PR merge)
archive               Archive: started
merge_landed          Merge landed: parser -> main (PR merge, https://forge.example/acme/demo/pull/7, commit decaf001)
archive               Archive: completed
```

### The busy guard (structural-verb lock)

A workstream is **busy** when durable evidence says a live worker stands on it: a stamped `runner_stage` or a non-empty `runner_run_id`, confirmed by liveness. A claim's liveness is asked of the cycle workflow its `runner_claim_token` names (`run-cycle:<project>:<ws>:<parentRun8>:<tag>`), and of the run workflow (`run:<project>:<ws>`) when there is no token; a stamp with no claim asks the run workflow. The claim covers the window between a run claiming the workstream and entering its first substage, where no stamp exists yet. Both halves are required — the stamp or claim alone may be a crashed leg's leak (housekeeping's orphan sweep is the expiry for a leaked stamp), and workflow-openness alone would deadlock the human gates, where workflows stay open for hours parked. Liveness never fails open: when it cannot be determined, admission refuses on the unknown answer with the lookup failure as its cause — a spurious refusal costs the operator a retry, a spurious pass is a clobbered plan. A residual `starting` / `stopped` stamp is a retired value, not a stamp (`fsm.RetiredRunnerStages`): only a claim beside it counts. With neither a stamp nor a claim, liveness is not consulted.

A claim is two columns. `runner_run_id` is the run id, minted once at dispatch and shared by every cycle and continue-as-new link of the run. `runner_claim_token` is per cycle: the cycle's own child workflow ID, which does not carry the run id. A cycle's claim (`runflow.RegisterRunner`) lands only on an empty row or on the writer's own claim -- its token, or an untokened claim of its run (a startup-resume pre-claim, a gate continuation's re-claim). An untokened claim of another run is replaced without a probe: every claim writer runs inside its own run's workflow, and `run:<project>:<ws>` is one per workstream, so another run's untokened claim is presumed stale; the takeover records an informational `runner_claim_takeover` row naming the replaced run, which never lists among the taking-over run's current errors. A tokened claim of another cycle is replaced only after the liveness probe confirms its cycle closed, asked of the row as read and fail-alive; a refused claim writes nothing on the row, records a `system_error` naming both claims, and its cycle stands down. Every exit clears the token alongside `runner_run_id`, and a release carrying a token lands only on that token or an untokened claim of its run, so a cycle's late release cannot clear a later cycle's claim or stamp in the same run; the outer leg's tokenless release lands on any claim of its own run, so it clears a cycle claim its run leaked, and never on another run's tokened claim; a tokenless cycle release (a pre-token activity) never clears a tokened claim.

The run markers are keyed the same way. A substage stamp (`runflow.RecordRunnerSubstage`), the blocked-CLQ marker (`runflow.MarkRunnerBlockedCLQAt`) and the gate continuation claim (`runflow.ResumeFromHumanGate`) are written only onto an empty row or the writer's own. A stamp or marker lands in one statement only while `runner_claim_token` is empty or the writer's token; the outer leg's tokenless `merge_gate` / `final_review` stamps also land on any claim of their own run, whatever cycle token remains, and clear that leaked token so the row reads as the run's claim and liveness asks the run workflow; any other tokenless writer naming a run is refused on a tokened claim; no stamp asks the probe or replaces a holder. A substage stamp's ownership is decided before its implementing sub-FSM check, so a late stamp over another holder's stamp is refused as superseded rather than as an invalid transition. The continuation claim is tokenless and follows the claim rule above: it lands on an empty token whose `runner_run_id` is empty or its own run's, takes over another run's untokened claim, or lands after the probe confirms a tokened holder closed. A refused write changes nothing, emits no `stage_changed`, and records a `system_error` naming the writer (its token, else its run id) and the holder. A cycle whose stamp or marker is refused stands down like a refused claim: no further substage work, run result, release or outcome, and the run starts no further cycle. A refused continuation ends the run the same way, before a reject's worktree reset and the decision's transcript, run-row reopen or transition, and with no gate re-entry: a reject-with-reset resets the worktree only once its claim is admitted.

A provisioning-redispatch claim (startup recovery sets `runner_run_id` on a `provisioning` workstream with no stamp) reads busy while its workflow is live. Startup recovery claims only a row whose `runner_run_id` and `runner_claim_token` are both empty. The claim window has no timeout, and no timer or reaper replaces a claim: a verifiably closed workflow unlocks it, a live or indeterminate one holds it.

A pending approve/reject is also durable evidence that a continuation can
select work: structural edits are refused from signal submission through
runner ownership. Reset/replan may cancel this handoff; neither bypasses an
actual live runner stamp. The handoff uses the transitional columns.

The lock is not a new primitive. It is the runner half of `no_active_work` (`server/internal/fsm/guards_activity.go`), the one activity guard on every operator edge that must not interleave with running work, surfaced through `available_actions` like every other guard and deduplicated on each edge. It asks each owner that can be executing on the workstream, by its execution evidence through the shared activity providers and request-scoped probes: the runner's process (`runner_pid`) and its claim or stamp as above, the stage's operation owner (`merging`, `resolving`, `rebasing`, `provisioning`), the merge workflow at every stage (a PR-mode merge runs at `pr_open` / `pr_approved`), the PR push whenever the workstream holds a PR, the PR create where one can run (a pre-PR publish state), and agent work (live `active_agent_invocations` rows, the PR reopen and recovery-answer workflows). It never reads a stage, `runtime_status` or the dashboard spinner as proof of inactivity, and skips no probe for display precedence: a push at a PR state, or beside a failed run the display shows instead, refuses. The first owner found running refuses with a reason naming the work and saying it must finish first; with none running, an owner that could not be asked refuses as unknown, its lookup failure carried as `GuardResult.Err` and through the refusal's Diagnostic cause. a start_merge re-admitting its own merge does not ask about that merge; and the engine's own transitions (internal transitions, publication landings) evaluate no guards, so running work completes itself.

The busy guard is not the only precondition a structural verb can carry. `skip` also carries `has_undone_commit` (`server/internal/fsm/guards_plan.go`) on every one of its edges: there has to be a micro-commit left to skip, which is the 409 the endpoint already answered without one. So `skip` is unavailable at `ready_to_merge`, `pr_open` and `pr_approved` — where every micro-commit is `Done` — with nothing busy at all, and on a plan that is missing or malformed. It rides the trigger, so every read withholds it alike.

`add-commit` also carries `no_pending_recovery_question` (`server/internal/fsm/guards_recovery.go`) on every `add_commit` and `add_fix_commit` edge, and every `all_commits_done` edge carries `no_run_past_recovery_question`. While a merge-gate recovery question is pending on the workstream, answering it is the one repair-direction path. The add-commit endpoint refuses with a Diagnostic naming the question and `hashd answer`, before anything is dispatched or changed, and the add-commit activity asks again before its planner runs and at the write. A run over a plan with no undone micro-commit goes from select straight to the merge gate, past the clarification check, so in any state the run endpoint refuses it the same way (`--run-anyway` included) and its `all_commits_done` row is refused. A run with work left is not refused: its clarification check stops it on the blocking question. Both guards lift once the question is no longer pending.

`hashd story add-commit` fires `add_commit` and takes its destination from the contract, the row's guards evaluated at the write: `ready_to_merge`, `merge_test_failed` and `merge_conflicts` return the workstream to `active` with the append. At `merge_conflicts` the runner first confirms the conflicted attempt is abandoned and aborts a leftover rebase of the workstream's own branch. When the attempt cannot be abandoned, add-commit is refused before the planner runs and nothing changes. From `active`, `implementing` and `awaiting_human_review` it stays. Add-commit is not offered at `pr_open` or `pr_approved`; work is added to a PR-state workstream with `hashd reject`.

**Unlocked at the parks** — the states that exist to wait for a human, all evidenced by cleared run markers: `awaiting_human_review`, a CLQ-blocked run, and the `merge_test_failed`-class failure states. The claim does not lock them, because every cycle and outer-leg exit releases its own claim: a release keyed to a run and cycle whose claim another run, or a later cycle of the run, has since taken changes nothing and stands down. On a workstream that holds no runner claim, the outer leg's release clears `runner_stage` only when it holds `merge_gate` or `final_review`; any other stamp, such as a merging substage, is left as found and the release stands down. The cycle's release clears only the cycle's own substage stamps there, the case of a cycle whose best-effort claim never landed.

A command is **structural** when it can rewrite what a live worker stands on — the plan document, the worktree, or the run's structure. That one rule sorts every command into four classes:

| Class | Verbs | Rule |
|---|---|---|
| Structural | `replan`, `reset`, `edit-commit`, `add-commit`, `skip`, plan-carrying `PATCH` | Refused while busy (the shared guard); refused by contract from flow-owned states (`merging`, `resolving`). `skip` additionally carries `has_undone_commit`, so it is withheld wherever the plan has nothing left to skip, busy or not; `add-commit` additionally carries `no_pending_recovery_question`, so it is withheld while a merge-gate recovery question is pending |
| Append | `feedback`/guidance | A state-table verb: guard-less self-loop rows in every stage an agent can still run for the workstream (`provisioning`, `active`, `implementing`, `awaiting_human_review`, `ready_to_merge`, `final_review_with_concerns`, `merging`, `merge_test_failed`, `merge_conflicts`, `resolving`, `rebasing`, `pr_open`, `pr_approved`) — so it is accepted while work runs, appending only, rewriting nothing a worker stands on — and no row at `merged`, `closed` or `closed_no_changes`, where the workstream refuses it |
| Capability | `pr push`, story `update-criteria` | No FSM transition, so no contract edge gates them; offered through an availability capability row that mirrors the endpoint's own preconditions (for `pr push`: an open PR, a branch, no publish already in flight, and no merge workflow open -- refused with `no_active_work`'s merge reason). The busy guard does not apply — a plain push rewrites nothing a worker stands on — except to `--sync`, which rebases and so takes it explicitly |
| Park | `approve`, `reject`, `answer` | Allowed exactly at their parks — the states those verbs exist for. `reject` takes `no_active_work` on every one of its edges: `awaiting_human_review`, `pr_open` and `pr_approved`, and, with `plan_finished`, `ready_to_merge` (which also keeps `no_pending_recovery_question`), `final_review_with_concerns` and the `active` self-edge, so a finished plan's reject waits while the final review or the merge gate runs. Running work refuses it at once, without cancelling that work or queueing the reject; an activity check that could not be read refuses as unknown. A pending decision is not activity for reject, which re-delivers it once its runner is gone and is refused while that runner lives |
| Terminal-intent | `close`, `cancel`, `remove` | Not busy-gated; contract edges still apply. Workstream close confirms workflow closure before changing state or removing the worktree; cancel/remove retain their teardown paths |

Machine writers (janitor, housekeeping, runner internals) are a fourth caller class outside the table: liveness-gated with busy-skip — they never queue behind the guard and never fight the operator for it.

```mermaid
flowchart LR
    subgraph busy["BUSY -- runner_stage stamped or runner_run_id claimed x workflow live"]
        W[live worker<br/>implement / final_review / merge_gate]
    end
    subgraph parked["PARKED -- run markers cleared"]
        P[awaiting_human_review<br/>CLQ-blocked<br/>merge_test_failed-class]
    end
    S[Structural commands<br/>replan, reset, edit-commit,<br/>add-commit, skip,<br/>plan PATCH] -- refused (409, guard reason) --> busy
    S -- allowed --> parked
    A[Append command<br/>feedback: state-table self-loop rows<br/>in the stages agents can still run] -- not busy-gated --> busy
    A -- not busy-gated --> parked
    A -- refused (409, lane.position.merged / closed) --> M[merged and closed workstreams<br/>no agent reads appended guidance]
    C[Capability commands<br/>pr push, story update-criteria] -- not busy-gated<br/>(a sync push takes the guard) --> busy
    C -- not busy-gated --> parked
    G[Park commands<br/>approve, reject, answer] -- only here --> parked
    T[Terminal-intent<br/>close, cancel, remove] -- not busy-gated;<br/>close requires confirmed closure --> busy
```

Offered and accepted are one computation: the endpoints gate through the same availability rows the UIs render (`requireWorkstreamTrigger`), and the drift test (`command_contract_drift_test.go`) requires every mutating route and every contract trigger to be classified — a command cannot ship half-wired.

A gate on the guidance verb (`POST /workstreams/{id}/feedback`) governs that
verb, not a workstream's directives: the directives editor
(`PUT /directives/workstream`) is deliberately not gated at the human parks and
is guarded by its revision token instead
([Agent management](docs/AGENT_MANAGEMENT.md#two-write-paths-and-what-each-one-guards)).

### Substage (sub-FSM)

Stages with internal sequencing have their own sub-FSM. The substage field
tracks position within that sequence; the stored macro `status` is the
lifecycle stage, not its working/waiting state. A recorded sub-FSM exit and
the receiving parent flow determine where ownership goes next.

Implementing and merging enforce known same-domain transition pairs;
provisioning currently checks names only. Validation can be skipped on a failed
prior-state read, and writes have best-effort failure paths. Definition and
enforcement are not equivalent. The declared sub-FSMs are:
- **`implementing`** — runner inner loop. **Formalized.** Contract at `server/internal/fsm/implementing_substages.json`, loaded as `fsm.ImplementingSubstages` by `server/internal/fsm/fsm.go`. See **Implementing sub-FSM** below for the transition table.
- **`merging`** — merge sequence. **Formalized.** Local merge records `acquire_lock → pre_merge_tests → post_rebase_test → checkout → merge_attempt → finalize`; PR merge records `acquire_lock → pre_merge_tests → post_rebase_test → pr_merge → finalize`. The `post_rebase_test` substage verifies the rebased tree in the worktree after rebasing onto fresh main and before any merge lands, as the post-rebase check below chooses. When the scope has a `lint_cmd`, the verification runs the lint check first, wherever it is about to run the gate's own command or its fast check (never on a build-only, document-only or no-proof decision), stamped `post_rebase_lint` when the verification runs under `post_rebase_test`, and back to `post_rebase_test` once lint passed. A lint failure is the verification's failure, titled `Post-rebase lint failed`, and the tests do not run. `post_rebase_lint` has no timeout row of its own and is bounded as `post_rebase_test`.

Post-rebase check: one policy, `DecidePostRebaseCheck`, chooses what verifies a rebased tree on every path -- the landing path, the PR path, the approved-PR chute (`RunMergeApprovedLocked`), the merge gate's auto-rebase leg and the resolve legs. Its proof is a pass of the merge gate's full test command for the tree the branch held before the rebase, in one of three forms: a pass recorded for exactly that tree; the full+fast pair for the plan's last micro-commit (see Test verdict cache); or a pass on an earlier tree that the workstream's recorded clean sync rebases alone carried to it (`ReadCleanRebases`, every commit replayed unchanged). Clean rebases never carry a full pass of a command whose executable runs from inside the checkout (such as `./scripts/ci-local.sh`): no key is computed for the earlier tree, so the lookup misses and the full command runs, as with no proof. A clean rebase of a proven tree is verified by the configured build alone, or by no ordinary proof when the build is unconfigured or explicitly skipped. A rebase whose conflicts were resolved -- by union, regeneration or AI resolution -- over a proven tree runs the configured build and then the scope's fast check (`fast_test_cmd`, the target repo's on a multi-repo project), and the full command when no fast check is configured or it cannot be parsed. With no proof, the full command runs, and its recorded reason names the command and why no proof holds. Automatic recovery verification always runs the full command. No setting or migration changes the choice: `gates.commit_check` is the per-commit test stage's, and migration preparation and review stops still run before the check. Inside the chute the decision needs no proof: a document-only change is exempt from the build too, a clean rebase builds, and a successful AI conflict resolution runs the build and the fast check, or the full command when no fast check is configured; resolution provenance is recorded only after the selected verification succeeds. A narrowed fast pass cannot discharge an unrestricted required command, even with identical argv. A preparation that needed no rebase reuses a recorded pass of the merge-gate test command for exactly the content the branch holds. With none recorded, it is checked as a clean rebase is (build only) when clean sync rebases alone carried a full pass of that command to the branch head; a resolved conflict, an AI resolve or a commit since then on the way runs the command. A command that runs there still validates its exit tree, so a pass on content the command changed is not recorded for reuse. In the chute and in recovery, the build and the test confirm a passing run's tree by its tracked content: the checkout fingerprint over the tree's paths (the snapshot tree's for the build, so the files a regeneration commits count, and HEAD's for the test) must match the committed tree at command exit, with HEAD unchanged. Untracked files a passing command leaves are the gate side-effect policy's to report and clean, not a changed tree; a passing command that changed tracked content is still refused. A passing run whose input tree cannot be confirmed (a key or git error leaves no confirming reading) is an operational stop that parks nothing, while a passing run that changed tracked content or differs from the committed tree still parks at `merge_test_failed`, its record keeping exit 0 and naming why. The build uses the regeneration handling. Required commands remain independent: each preparation refreshes durable obligations, executes unpaid commands through the shared required-check loop and discharges only the commands actually paid. A build-only pass neither claims a full-command verdict nor retires unrelated failures. The `post_rebase_check` timeline and attempt evidence name the selected build or no-proof policy and the actual command executions, without manufacturing a full-test pass. Every post-rebase fast check -- the landing path's, the PR path's, the auto-rebase leg's and the resolve legs' alike -- is handed one deduplicated, sorted list holding two sets of paths: every path the rebased tree differs in from the new merge base (the branch's set), and every path the base changed between the merge base the pre-rebase tip sat on and the merge base the rebased tree sits on now (the base's set; `--no-renames` lists both paths of a rename, and deletes are listed). The run log line and the recorded touched-file record say how many paths came from each side, each side's own count before the union; the combined count is what `HASHD_TOUCHED_FILES_COUNT` carries and the list's sha256 that keys the fast verdict covers. The pair's fast-check run names the judged commit's parent as its tested commit, and its full run names the same commit or a branch head the workstream's recorded clean sync rebases alone carried to it, the pass the test stage's carried release stands on (see Fast check in the test stage); across such rebases the fast-check run pairs only if it was handed both sides' paths from the full run's tested commit. Any other rebase between the two passes, or one over the recorded commit, breaks the pairing. The full command runs instead of the fast check, and the reason is recorded, when the touched-file list cannot be handed over -- either side failing to be taken (a git failure, a pre-rebase tip that could not be read, a merge base either side of the rebase that cannot be derived as the fork point its tip sits on -- the workstream's recorded base never stands in for either -- or a touched path containing a newline from either side), all recorded on the fast check's fallback route as the reason the full test command ran instead of `fast_test_cmd`. Outside the approved-PR chute, a fast check that fails is followed by the full command on the same tree, always run rather than answered from a recorded pass, and the full command's verdict is the one reported, recorded and recovered; a fast failure the full command contradicts is recorded as a disagreement, and one followed by a full-command timeout stays on the blocked record beside it. The build, the fast check and that full command share one `test_timeout` deadline, as the test stage's phases do; a full-only verification gives each command its own. A narrowed pass -- build, none or fast -- never retires recorded post-rebase failures, and on the auto-rebase leg it stands for the gate's suite on the rebased tree, on the pre-rebase full pass it names: the gate runs its other checks there -- the trailing-whitespace fix and the up-to-date, diff and conflict-marker checks; lint only ahead of a fast check -- without running its suite again, and their pass finishes the merge gate -- the FIX's required verification, the secret scan, Ready. A commit made over the rebased head by those checks (a whitespace normalisation's) or by the gate's documentation step is verified as a rebase with resolved conflicts is: the build, then the fast check, or the full test command only where no fast check is configured or it cannot be parsed. A fast check's acceptance is recorded by a `test_verdict_reused` row naming that full pass and the fast pass that rests on it, and a row that cannot be recorded accepts nothing, so the full command runs on the same tree. Each verification after a rebase records a `post_rebase_check` timeline row naming the build that ran ahead of a fast or full check, then the check that ran, its touched-file count and the full-command pass it relied on, with the pair's fast pass or the clean rebases that carried it; one that narrows on the full+fast pair also records a `test_verdict_reused` row naming both of the pair's passes and, when clean sync rebases carried its full pass, the rebase range they carried it across. A landing verified by a narrowed check carries that full pass as its inherited verdict. The per-commit test stage does not take this decision: for the plan's last undone micro-commit whose full pass the workstream's recorded clean sync rebases alone carried to the head it runs on, it runs the fast check on the same both-sides list, and a passing fast check is the head's full evidence (see Fast check in the test stage). It records no `post_rebase_check` row; its `test_verdict_reused` row, naming the carried pass and the range it was carried across, and its `check_reason` record the narrowing. Document-only target advance: in the approved-PR chute alone, when the preparation inside the merge lock rebased the branch without a conflict and either form of the pre-rebase proof holds, and every path the target changed between the target revision the proven pre-rebase tip sat on (its fork point, derived strictly from the workstream's recorded base, as the fast check's base side is) and the target the branch was rebased onto is a workflow-owned REQS/SPEC file, the rebase is not verified: no build, fast check, full test command or review runs because of it, whatever `gates.commit_check` or `fast_test_cmd` say. The range is one tree diff, so every target commit in it counts, an earlier one as much as the latest; no commit message and none of the branch's own paths are read. REQS.md and SPEC.md are workflow-owned only in the `repo` and `none` spec modes -- the same rule the managed-file sweep and the implementer artifact guard use -- so in `local` and `external` modes they are ordinary files and earn no exemption, and no other file (DAS_PLAN.md included) ever does. A git failure, a fork point that cannot be derived or an empty diff is not eligible, and the rebase builds, as any clean rebase does. Recovery verification still verifies in full and a conflicted rebase takes the conflict policy; a migration trigger or renumber prevents the document-only exemption but a clean rebase still builds; recorded repair checks still run. The exemption records no verdict and reuses none, keeps the verification's tests not skipped by policy, and like a fast pass never retires recorded post-rebase failures, unless a recorded repair check that is the gate's own test command runs and passes, which makes it a full pass. Its `post_rebase_check` row has gate `document_only`, no gate outcome and no command, names the pre-rebase pass it retained (for the full+fast pair, both legs and the clean rebases that carried the full one), the covered and new target revisions and the changed paths, and says the decision omitted the build gate and the gate test command because every target change in that range is in workflow-owned REQS/SPEC, with any required check's result reported beside it; the merge attempt's preparation record carries the same facts. Publication and the forge merge then proceed on the rebased branch as after any passing verification. The exemption also covers every later preparation in the same hold of the merge lock, when the target advances again outside hashd -- the stale-base guard refuses the push, or the base re-read before the forge merge finds it moved: the head an exempted preparation left has no recorded pass of its own, so when no fresh proof holds for the next preparation's pre-rebase tip and that tip is still the head the exempted preparation left, the original proof is retained and the range keeps measuring from the target revision that proof covered to the new target, judged by the same rule, so any change outside workflow-owned REQS/SPEC since that revision is built, as any clean rebase is. A fresh proof is used with its own covered revision instead. A preparation verified another way ends document-only retention; clean build-only preparations may retain the earlier full-test evidence without extending document-only eligibility. A fast pass establishes no new full proof. The retention lives only in the hold: an activity retry starts again from the first preparation's lookup. Each exempted preparation's row and preparation record name the retained proof and the whole compared range. The landing path, the merge gate, the resolve legs and the per-commit test stage never take it.

In-hold dropped documentation rewrite: inside the approved-PR merge hold (`RunMergeApprovedLocked`), if the hold's rebase drops a conflicting `merge_doc_update` tip, once that preparation's existing verification passes hashd writes the documentation on the rebased code before publishing and asking the forge to merge (through `WriteLaneDocs`). The rewrite keeps the existing merge lock without re-entering the queue, adds no extra test or proof beyond what the hold's rebase already required, and displays only the `pre_merge_tests` substage and the `pm_docs` agent invocation (never a waiting-for-approval state). In `spec_mode repo`, the limits of `merge_gate` and `pre_merge_tests` each add `stages.pm_docs.timeout` (when configured as a positive budget; an unlimited `stages.pm_docs.timeout` or any other `spec_mode` keeps the limit) across the stage deadline, housekeeping sweep, and deadline descriptions.

- **`provisioning`** — **Defined; names validated, transitions not enforced.** `resolve_base_sha → worktree_create → setup_hook → baseline_tests → plan_generate`, with explicit failure exits and `plan_generate_complete` returning to the parent flow. Contract: `server/internal/fsm/provisioning_substages.json`.

Merge does not require the target branch to remain at the base SHA used by
`post_rebase_test`. Target movement alone does not reject the merge. Git
conflict handling, non-overwrite protections and forge-required checks still
apply; this policy accepts that later base changes were not tested together
with the story. Merge-time tests remain in place.

#### Implementing sub-FSM

States: `preflight`, `select`, `clarification_check`, `concern_triage`, `implement`, `lint`, `test`, `adjudicate`, `adjudicate_test`, `adjudicate_build`, `rerun_test`, `rerun_build`, `review`, `adjudicate_review`, `qa_gate`, `commit`. (`breakdown` runs before `select` but is not a tracked sub-FSM state — like the initial breakdown, the escalation partial breakdown sets `runner_stage="breakdown"` without an FSM transition.)

Each implement-loop judge stamps its own substage, so the status read's `(<runner_stage>)` names the judge that is running: `adjudicate_test` (test-conflict judge), `adjudicate_build` (build-conflict judge), `adjudicate_review` (review-conflict judge). All three keep the adjudicate stage's bounds -- `stages.adjudicate.timeout` for the agent call and the `runner_stages.adjudicate` row for the housekeeping sweep (`stagetimeout.RunnerStageBound`) -- and record their run-row stage as `adjudicate`. The shared `adjudicate` state and its transitions remain so a stamp written before the per-judge stamps still validates and is still swept.

A re-run of the failing command that the test or build judge asks for stamps its own substage, so the status read names it while it runs: `rerun_test` (requested by the test judge), `rerun_build` (requested by the build judge). A re-run is the test stage's command run again: it leaves its judge's stamp, reaches every destination the `test` stamp can reach, and can return to its judge. Both stamps keep the test stage's bounds -- `test_timeout` and the `runner_stages.test` row with its sweep margin (`stagetimeout.RunnerStageBound`) -- and add no setting. The runner cycle stamps them when a judge's retry is honored (Test-Conflict Escalation, "The judge-requested re-run").

When the scope has a `lint_cmd`, the lint stage stamps `lint` between `implement` and `test`: the test stage's own one-check run with the lint command as its check, its full command (no fast check), no build and no pre-commit hook (the test stage runs both), and an empty baseline. It takes the hold boundary before the pair and the `test` stamp after it takes none, so no edit lands between a passing lint and the tests it lets run. A lint failure goes straight back to `implement` with the lint output and the note that the tests did not run, under the same attempts and with no judge; a lint timeout or a lint command that did not exit normally ends the run failed at `lint`. Its timeline rows are `Lint PASSED` and `Lint FAILED`, and its loop events name the trigger `lint_failure`. It runs only where the tests run, so not with `tests_skipped`; in a review-first end game it goes with the tests: deferred to the merge gate with them when `workflow.final_commit_test` is `none`, and run before the final commit's test when it is `fast` or `full`. A lint stage never runs the last micro-commit's merge-gate command or an automatic FIX's required verification, which are the tests'.

Transitions:

| Trigger | From → To |
|---|---|
| `preflight_pass` | `preflight` → `select` |
| `select_pass` | `select` → `clarification_check` |
| `clarification_clean` | `clarification_check` → `concern_triage` |
| `triage_complete` | `concern_triage` → `implement` |
| `implement_pass` | `implement` → `test` |
| `implement_pass_lint` | `implement` → `lint` (the scope has a lint_cmd) |
| `lint_pass` | `lint` → `test` |
| `lint_fail` | `lint` → `implement` (lint failure: straight back to implement with its output, no judge) |
| `test_pass` | `test` → `review` |
| `test_fail` | `test` → `implement` (build failure: straight back to implement) |
| `test_conflict` | `test` → `adjudicate` (the shared judge stamp written before the per-judge stamps) |
| `adjudicate_resolve` | `adjudicate` → `implement` (a stamp written before the per-judge stamps) |
| `judge_test` | `test` → `adjudicate_test` (test failure: judge the conflict) |
| `adjudicate_test_resolve` | `adjudicate_test` → `implement` (REGRESSION/OBSOLETE verdict) |
| `judge_build` | `test` → `adjudicate_build` (repeated build failure signature: judge it) |
| `adjudicate_build_resolve` | `adjudicate_build` → `implement` (FIXABLE verdict: one directed retry) |
| `rerun_test` | `adjudicate_test` → `rerun_test` (the test judge asked for a re-run) |
| `rerun_test_pass` | `rerun_test` → `review` |
| `rerun_test_fail` | `rerun_test` → `implement` |
| `rerun_test_conflict` | `rerun_test` → `adjudicate` |
| `rerun_test_judge_test` | `rerun_test` → `adjudicate_test` (the re-run failed: back to its judge) |
| `rerun_test_judge_build` | `rerun_test` → `adjudicate_build` |
| `rerun_build` | `adjudicate_build` → `rerun_build` (the build judge asked for a re-run) |
| `rerun_build_pass` | `rerun_build` → `review` |
| `rerun_build_fail` | `rerun_build` → `implement` |
| `rerun_build_conflict` | `rerun_build` → `adjudicate` |
| `rerun_build_judge_test` | `rerun_build` → `adjudicate_test` |
| `rerun_build_judge_build` | `rerun_build` → `adjudicate_build` (the re-run failed: back to its judge) |
| `review_approve` | `review` → `qa_gate` |
| `review_request_changes` | `review` → `implement` |
| `judge_review` | `review` → `adjudicate_review` (the blocker set repeats — deadlock — or a finding tagged `against: plan` first appears; see Review-Conflict Escalation) |
| `implement_judge_review` | `implement` → `adjudicate_review` (the implementer stopped with a validated review objection against a current finding; see Review-Conflict Escalation) |
| `adjudicate_review_resolve` | `adjudicate_review` → `implement` (CARRY verdict: one directed retry against the closed list) |
| `resume_judge_test` | `clarification_check` → `adjudicate_test` (a run resuming at the test judge from a recorded stop; see Judge-failure stop) |
| `resume_judge_build` | `clarification_check` → `adjudicate_build` (a run resuming at the build judge from a recorded stop) |
| `resume_judge_review` | `clarification_check` → `adjudicate_review` (a run resuming at the review judge from a recorded stop) |
| `qa_pass` | `qa_gate` → `commit` |
| `commit_pass` | `commit` → `select` |
| `commit_refused_repair` | `commit` → `implement` (recognized lint refusal with the automatic repair unspent; see Commit rejection carryover) |

Terminal triggers (exit-to-caller; control leaves the sub-FSM):

| Trigger | From | Exit reason |
|---|---|---|
| `select_complete` | `select` | all commits done |
| `clarification_blocked` | `clarification_check` | clarification needed |
| `implement_blocked` | `implement` | implementer stopped: clarification requires an answer; a block without clarification parks for human review |
| `review_human_gate` | `review` | awaiting human review |
| `qa_fail` | `qa_gate` | qa gate blocked |
| `adjudicate_blocked` | `adjudicate` | test/build/review conflict needs a human decision (a CANT_TELL, or a REQUIREMENTS_CONFLICT / ARCHITECTURAL_DECISION escalation, in every mode) |
| `adjudicate_test_blocked` | `adjudicate_test` | test conflict needs a human decision; test failure when the failing run named no failing test (its command failed outside any test it reports, or the pre-commit hook refused) |
| `adjudicate_build_blocked` | `adjudicate_build` | repeated build failure needs a human decision |
| `adjudicate_review_blocked` | `adjudicate_review` | review non-convergence needs a human decision |

These terminal triggers return control to the parent. They do not by
themselves prove that parent notification, persistence or continuation work
has finished. The parent must record its own working or waiting position.

#### Provisioning sub-FSM

Each workstream gets a private worktree under hashd's exclusive control. Only hashd and the agents it assigns modify that checkout, from provisioning through cleanup. The same rule applies on local and remote runners. A runner's accepted record of a hashd operation is evidence of that operation. Shared upstream branches such as `dev` and `main` can advance independently, and hashd accounts for that movement when it rebases or merges the workstream.

When the workstream already records a PR, initial provisioning checks out the
recorded source branch's verified origin commit with its history intact. It
resolves the recorded target through the same owner-authorized origin read and
records their common ancestor as `base_sha`, even when the target has advanced.
The checkout starts at the source head, not at that comparison base. A retry
keeps an already recorded base and reattaches an existing workspace without
resetting its commits or unfinished work, but still verifies both required
origin refs. Missing or unreadable refs, or no common ancestor on initial base
selection, stop provisioning with an actionable `provision_error` and Run retry
instructions. Local branches and tracking refs cannot substitute for the remote
read. Provisioning preserves the recorded branch, target, PR number and URL;
it neither claims a replacement name nor creates a remote branch. Setup and
baseline checks retain their normal behavior on the prepared workspace in both
deployment modes. A PR baseline records the tested source commit when clean;
its comparison base remains separate. It can reuse its own established baseline,
but cannot inherit or wait on a fork-point baseline from another workstream,
and its source execution never reports a target-branch test result. It is also
ineligible as a baseline-producing peer for ordinary workstreams. Target
movement cannot clear source baseline failures: named failures retain the
explicit acceptance gate, and unparsed retries return to provisioning without
rebasing the source or replacing its comparison base.

The provisioning attempt owns setup through the following progression. A
failure returns to the parent with failure evidence; it does not create a
new macro failure state. Successful completion permits the parent to enter
`active` and continue the run, not to infer that the whole run is idle.

| Trigger | From -> To |
|---|---|
| `resolve_base_sha_pass` | `resolve_base_sha` -> `worktree_create` |
| `worktree_create_pass` | `worktree_create` -> `setup_hook` |
| `setup_hook_pass` | `setup_hook` -> `baseline_tests` |
| `baseline_tests_pass` | `baseline_tests` -> `plan_generate` |

| Exit trigger | From | Result returned to parent |
|---|---|---|
| `resolve_base_sha_failed` | `resolve_base_sha` | Base resolution failure; `provision_error` populated |
| `worktree_create_failed` | `worktree_create` | Worktree creation failure; `provision_error` populated |
| `setup_hook_failed` | `setup_hook` | Setup failure; `provision_error` populated |
| `baseline_tests_failed` | `baseline_tests` | Baseline failure; `baseline_failures` or `baseline_unparsed` populated |
| `plan_generate_complete` | `plan_generate` | Provisioning complete; parent advances to `active` |

**Repository `tests_skipped` bypass.** When the target repository has
`tests_skipped` enabled, `baseline_tests` takes the same disabled-baseline path
as `workflow.baseline_tests=false` before provisioning looks up recorded
verdicts or matching running peers: neither `test_cmd` nor its
`merge_gate_test_cmd` fallback executes, previously recorded baseline failures
are not consumed and require no override, and matching live peers on the same
base do not cause waiting. Unrelated provisioning steps (`resolve_base_sha`,
`worktree_create`, `setup_hook`, `plan_generate`) still run. The bypass is
scoped to the target repository, so other repositories in a multi-repo project
retain ordinary baseline policy. Clearing `tests_skipped` restores ordinary
baseline policy for subsequent starts on that repository.

**Waiting for a matching running baseline.** When `baseline_tests` finds no
reusable recorded verdict yet (and baseline tests are neither disabled nor
skipped by `tests_skipped`), the server -- on a plain retry of a recorded
stop whose own evidence and shared evidence both lack complete failure
identification, too --  checks whether an earlier live
workstream in the same project is already at `provisioning` / `baseline_tests`
with a live run claim for the same repository identity, `base_sha`,
effective baseline command and setup command (and not skipped). Matching peers are ordered by
their newest `baseline_tests` `stage_changed` event id (ties broken by
workstream id), so only the earliest peer runs the check and every later peer
waits on that single runner without cycles. While waiting, the story keeps its
live claim at `provisioning` / `baseline_tests` (`runtime_status` stays
`running`), narrates a `stage_changed` progress row naming the waited-on story
and short base commit (re-narrating if the waited-on peer changes), and polls
`provision_baseline` without re-stamping. The wait ends when the server returns
no earlier peer (because the awaited run finished and recorded reusable
evidence, left `provisioning` / `baseline_tests`, or lost its claim), when the
remaining provisioning budget (`timeouts.workflow.provision`) drops below
`test_timeout` -- twice `test_timeout` when the check selected a setup
command, once for it and once for the tests -- or when the story's context is
cancelled. If the remaining provisioning budget is already less than that
when the wait would start, the story does not wait and runs the check at once; with no provisioning
deadline, the wait has no time bound. The wait counts inside the
`baseline_tests` housekeeping bound: `runner_stages.baseline_tests.timeout`
(default `config`, resolving to `test_timeout`), plus a positive `test_timeout`
for the setup command selected at baseline entry and `timeouts.orphan_reap_margin`
when the resolved stage budget is positive. A zero or NA budget disables
elapsed-age reaping; the enclosing provisioning deadline still applies. On exit,
if reusable evidence is now available the story inherits it through the
baseline reuse and policy path; otherwise it logs (and narrates, if it
waited, without re-stamping `baseline_tests`) why it stopped waiting -- either
that the remaining provisioning budget would no longer cover `test_timeout` or
that the waited-on run ended without a usable result -- and runs the baseline
check itself.

**The baseline's setup command.** The `baseline_tests` entry selects the
target repository's `setup_cmd` with its baseline command, records both on its
`stage_changed` row (`baseline_command`, and `baseline_setup` when a setup
command is configured), and both govern the check, its wait and its
inheritance until provisioning leaves `baseline_tests`, whatever the
repository's setting becomes meanwhile. A recorded verdict stands for the
check, from the workstream's own source or the shared index, only when it ran
after the same setup command, none for none: the setup command is part of the
verdict's key, its commit association and its provenance (`setup_command`), and
a repository without one keeps the keys and associations recorded before setup
existed. Reuse and waiting are decided before setup runs: an inherited verdict
and a waiting peer run no setup, and a disabled or skipped baseline or one with
no test command runs none. A check that executes runs the setup command
immediately before its baseline command, in the same checkout and project
environment, under its own application of `test_timeout` (none when
`test_timeout` sets no limit); the setup spends none of the tests' time. The
verdict key and tested commit are read before setup, from the checkout the
base gave, and the build side-effect policy is applied once, after the tests,
to what both commands left. A setup that does not start, exits non-zero or
times out stops provisioning with `provision_error` "Setup failed for
repository <repo>" (source `setup.failed`), whose next step edits that
repository's setup command; no test runs and no test verdict, red baseline or
acceptance is recorded, and the setup's whole output is kept as its execution
evidence. A setup timeout names `test_timeout`. The provisioning deadline's
setup allowance is sized when the run begins (none when
`timeouts.workflow.provision` is unlimited). When a check that executes, after
reuse and any wait, would run a setup command a bounded stage's allowance does
not cover -- set, or `test_timeout` raised, while the run waited -- provisioning
stops before any command with
`setup.unbudgeted`, whose next step retries the run, which begins sized for
the selection.

**Branch names, micro-commit subjects and PR titles.** `branch.template` (default
`feat/{ws_id}`) names the workstream branch from `{type}` (`fix` for a bug
story, `feat` otherwise), `{work_item_id}` (the story's leading tracker
link), `{story_id}`, `{ws_id}` and `{slug}` (the title as lowercase ASCII
words, at most 40 bytes). A story without a work item, under a template
that uses `{work_item_id}`, is named `feat/{ws_id}`. git decides what is a
branch name: `hashd project config set` refuses a template whose rendering
`git check-ref-format --branch` refuses, and so does the run. The run
endpoint names the branch unique against every workstream row and the
repo's local branches, a branch below the name (`name/...`) counting as
taking it, and suffixes `-2`, `-3`, ... past them; a local branch the name
would sit below refuses the run, since no suffix frees it. Provisioning
reads origin before it creates the branch: a name origin holds, or holds a
branch below, is re-suffixed and the rename recorded on the timeline
(`branch_renamed`); a branch on origin above the name fails provisioning.
An already recorded PR bypasses this name claim and keeps its source branch.
That association also applies on the first Run: reconciliation and publication
use the recorded PR number and URL, source branch and `base_branch`, including
a target different from the repository default. The all-complete leg publishes
the merge gate's tested head through the existing open-PR push route; it does
not create a replacement PR. Branch or target movement returns to verification
before publication. Review feedback, unresolved threads, readiness and merge
continue on the same PR and conversation. The configured completion policy
protects human reviews already present at adoption and rechecks for later
reviews at automatic rewrite boundaries.
The merge gate checks that policy before rebasing the checkout, including
when the target advances between preparation and verification; a refusal
leaves the reviewed head intact and blocks the run with the policy's reason.
Retained commits have ordinary workstream ownership and participate in cancel
and reset without exemptions;
reset retains its fork-point proof and review-protected publication.
`commit.subject_template` (default `{microcommit_id}: {title}`, variables
`{microcommit_id}`, `{title}`, `{story_id}`, `{ws_id}`) shapes the
micro-commit subject; system commits keep their fixed subjects. Nothing
reads identity from a subject: crash recovery uses the commit's intent
record. The final-review delta still reads a FIX's id from the text before
the subject's first colon until rewrites are recorded, so under a template
that does not lead with `{microcommit_id}:` the final review after a FIX
reviews the whole branch. `pr.title_template` (default `{title}`, variables
`{type}`, `{work_item_id}`, `{story_id}`, `{ws_id}`, `{title}`) shapes the
title of a pull request hashd opens when the caller supplies no explicit
title; `hashd project config set` refuses a template naming another
variable, before it is stored, and a reset returns the default. `{title}`
is the workstream title on one line, which is also the whole title when the
template names an ID the workstream lacks (a story without a work item
under `{work_item_id}`, a workstream without a story under `{story_id}`); an
ID the template does not name has no effect. `{type}` and `{work_item_id}`
are chosen as for the branch: the same story type mapping and the same
leading tracker link, the imported item before attachments in attachment
order. A nonblank explicit title (`hashd pr create --title`) wins whole and
reads no work item. The title is rendered when the PR is opened: an open
PR, or one hashd adopts, keeps its own, and the SPEC archive PR keeps its
fixed `SPEC update for ...` name.

#### Merging sub-FSM

These stages belong to the merge/publish operation, not to a second activity
classifier. `acquire_lock` can wait for a lock; `await_pr_approval` performs a
forge check and can then return a waiting result. Neither stage name alone
acknowledges that the owning workflow has finished its work.

| Trigger | From -> To |
|---|---|
| `lock_acquired` | `acquire_lock` -> `pre_merge_tests` |
| `pre_merge_tests_pass` | `pre_merge_tests` -> `post_rebase_test` |
| `post_rebase_test_pass_local` | `post_rebase_test` -> `checkout` |
| `checkout_pass` | `checkout` -> `merge_attempt` |
| `merge_pass` | `merge_attempt` -> `finalize` |
| `create_pr_pass` | `create_pr` -> `await_pr_approval` |
| `push_branch_pass` | `push_branch` -> `await_pr_approval` |
| `pr_approved` | `await_pr_approval` -> `acquire_lock` |
| `pr_merged_externally` | `await_pr_approval` -> `finalize` |
| `post_rebase_test_pass_pr` | `post_rebase_test` -> `pr_merge` |
| `pr_merge_pass` | `pr_merge` -> `finalize` |
| `base_moved` | `checkout` -> `pre_merge_tests` (the base moved outside hashd during the merge: prepared again) |
| `base_moved` | `post_rebase_test` -> `pre_merge_tests` (the same, before the forge merge) |

| Exit trigger | From | Result returned to parent |
|---|---|---|
| `merge_blocked` | `acquire_lock` | Lock unavailable or pre-checkout validation failed |
| `checkout_failed` | `checkout` | Checkout failed |
| `merge_attempt_failed` | `merge_attempt` | Merge failed or conflicts need resolution |
| `finalize_complete` | `finalize` | Merge finalized; any remaining archive work retains its own operation ownership |
| `create_pr_failed` | `create_pr` | PR creation failed |
| `await_pr_approval_blocked` | `await_pr_approval` | Waiting for PR approval or checks |
| `push_branch_failed` | `push_branch` | Push failed |
| `pre_merge_tests_failed` | `pre_merge_tests` | Pre-merge validation failed |
| `post_rebase_test_failed` | `post_rebase_test` | Post-rebase gate failed |
| `pr_merge_failed` | `pr_merge` | Forge merge failed |

#### Test-Conflict Escalation (adjudicate → partial breakdown → human)

When a previously-passing test goes red after an implement attempt, the loop does
**not** blindly re-run implement with "fix the code." It runs a bounded, tiered
escalation: a judge (Tier 1), then a **partial breakdown** that re-derives the
uncommitted plan tail (Tier 2), then a human (Tier 3). Budget: **judge×1 →
partial-breakdown×1 (per failing-test signature) → human** — no unbounded looping.

```text
test command did not exit normally (a signal, named or exit -1; cancelled;
no exit status, including never started)
   ─► failed: "the test command ended without a result hashd could read"
      (next step `hashd run <ws>`; no reading, no judge, no fix round)
test command stopped by test_timeout ─► test_timeout outcome, time-bound park

test red ─► adjudicate (judge, Tier 1)
              │
   verdict ──┼─ REGRESSION / OBSOLETE ─► implementer fix, 1 try ─► test ─► green ─► review
              │
              ├─ judge call failed ────────► failed: "The test judge could not run: <reason>"
              │                               (every autonomy mode; no verdict, no question)
              │
              ├─ activity deadline / infra exhausted ► failed (explicit retry)
              │
              ├─ CANT_TELL with retry, honored ─► rerun_test: the failing command once more
              │     ├ passes ─► review
              │     ├ times out ─► the test stage's timeout case
              │     ├ ends without a result ─► the no-result stop (no FAILED re-run verdict)
              │     └ fails ─► the same judge on the re-run's output (no offer: spent)
              │
              └─ CANT_TELL (final, or a refused retry), every mode
                                         ► judge CANT_TELL question (adjudicate_blocked, human)

  same failing-test-identity signature twice (after a REGRESSION/OBSOLETE retry)?
     ├ not escalated yet ─► PARTIAL BREAKDOWN (Tier 2)
     └ already escalated this signature ─► Tier 3: human gate (blocked)

PARTIAL BREAKDOWN  (= the `breakdown` engine re-invoked, scope=partial, 1 try/sig)
  re-derive the UNCOMMITTED tail; committed prefix frozen; worktree left intact
     ├ deadline / infra exhausted ─► failed (explicit retry)
     ├ Gatekeeper/Autonomous: apply ─► re-implement against the re-derived tail
     ├ Supervised: apply + block for plan review (hashd show / hashd run)
     └ can't resolve ─► raise a blocking clarification (human)
```

A red test first routes to a read-only judge substage (`adjudicate_test`) that
classifies the conflict **against the story's true requirement** (problem +
acceptance criteria) — deliberately distinct from the micro-commit task, which
may have over-specified something the requirement never asked for. A build
failure with a NEW error signature goes straight back to implement (the code
simply doesn't compile, and the loop is the right tool for a moving target);
one that REPEATS with an identical signature escalates through the
build-conflict ladder below.

**A test command that did not exit normally is not a test verdict.** Before any
failure reading, the test stage reads the execution's recorded outcome
(`mergeflow.ExecutionProcessOutcome.ExitedNormally`): a command ended by a
signal (named, or exit -1 with no name recorded), stopped by `test_timeout`,
cancelled, or with no exit status (including one that never started) gave no
result. Such a run gets no failure parsing, no failing-test reader, no
baseline exclusion, no unresolvable-command skip, no verdict reuse, no test
judge and no fix round. This holds for the configured test command, a
judge-requested re-run and an automatic FIX's required verification alike.
It covers the pre-commit hook leg too: a hook that did not exit normally takes
the same stop, naming the hook (`git hook run --ignore-missing pre-commit`) as
its command, and is never reported as refusing the change (no
`pre_commit_hook: REFUSED` row, no refusal `test.log` for the judge); only a
hook that exited normally with a non-zero status refuses it.
`test_timeout` keeps its own `test_timeout` outcome and the time-bound park.
Every other such ending fails the run at `test` with the title "the test
command ended without a result hashd could read" (`test.no_result`): its
`run_failed` row carries the Diagnostic, stating how the command ended in the
words of `test.log`'s ENDED block, the command and the execution's stored
evidence, with the next step `hashd run <ws>`. It parks nothing, so the
workstream stays `implementing` with Run offered. A judge-requested re-run that
did not exit normally records no FAILED re-run verdict (a timed-out one stays
TIMED_OUT), so it never returns to its judge as a failure. An operator's cancel
of the cycle takes the cancelled exit instead.

Verdicts (`server/internal/fsm/implementing_substages.json`; judge prompt in
`prompts/adjudicate.md`):

| Verdict | Meaning | Route |
|---|---|---|
| `REGRESSION` | the requirement never asked for this side effect; the change is wrong | back to implement: fix code, **keep the test** |
| `OBSOLETE` | the requirement supersedes the test; it encodes old behavior. An outdated test only: never an environment repair | back to implement: reconcile the test, recording it in `touched_tests` |
| `CANT_TELL` | requirement is silent, it's a scope/product call, or the failure is flaky, environmental or hard to read | the judge CANT_TELL question, in every autonomy mode (`adjudicate_blocked`) |
| `CANT_TELL` with retry | the failing output itself shows the same command may pass when it runs again; offered only as below | the judge-requested re-run, below; a refused request is the CANT_TELL above |

Separation of authority: the implementer may **fix its own code** freely, but
**only an OBSOLETE verdict authorizes a test change**. The judge is read-only
(no `Edit`/`Write`); it returns a verdict, the implementer acts on it, and any
test edit/deletion is declared in the implement result's `touched_tests` so the
terminal reviewer (which holds the acceptance criteria) re-checks it. An
unparseable verdict defaults to `CANT_TELL`.

**A failed judge call is a failed stop, not a ruling.** When the judge's agent
call fails after the agent attempt ladder -- a classified failure
(`context_exhausted`, `usage_limit`, an auth or API rejection, ...), an
in-process kill at `stages.adjudicate.timeout`, or a prelaunch refusal -- there
is no verdict to route. The run ends `failed` at `adjudicate` in every autonomy
mode: no clarification, no partial breakdown, no human gate. Its `run_failed`
record is titled `The test judge could not run: <reason>` (`build` and `review`
for the other two judges) and carries the call's catalogue `failure_code`, a
kill's deadline keys (bound, setting, explanation, next steps) and an
`output_transcript_id` linking the judge's recorded output. The failure reaches the workflow as an
activity outcome, so no Temporal retry re-runs it; `hashd run` retries it
explicitly. A judge that ran and ruled `CANT_TELL` routes as the table says.

**A judge whose activity errored is a failed stop too.** When the judge's
Temporal activity itself errors -- a StartToClose expiry, or any other error
once its activity retries are spent -- for a reason other than an
infrastructure interruption, the run ends `failed` at the judge's stage under
`The <judge> judge could not run: <note>`, where the note is the same
plain-language rendering every other stage failure gets (`test`, `build`,
`review`, and `concern-triage` for the oscillation judge, failed at
`concern_triage`). A StartToClose expiry keeps its deadline keys under that
title. No `failure_code` is recorded: an activity error carries no catalogue
code. An infrastructure interruption (heartbeat loss, a propagated
cancellation) keeps its own failed exit, whose note names the interruption
and the re-run. A run decides this once, at its start, through the
`judge-activity-error-fails-run` change it pins for its whole life and carries
across continue-as-new. Concern triage already ended `failed`,
so it takes the judge-named title on every run.

**Each implement-loop judge call records its inputs on its run.** Before every
test, build or review judge call in the implement loop launches -- after its
prompt renders, before the agent starts -- the server writes what that call is
handed onto its run (`runs.judge_inputs`): the judge kind, the story problem
and acceptance criteria, the micro-commit id, title and description, the
branch base, head and rendered branch section, the failing evidence as the
prompt carries it (the test.log excerpt beside the whole test.log, the build
excerpt beside the whole build capture, or the review round history), the
id of the worktree tree the judge runs in and the whole binary diff from the
branch head to that tree (the uncommitted change it judges is not in
base..head, and the diff keeps it in the record rather than only in tree
objects git may collect), the workflow's name for the call, the workstream's
`command_generation` at the call, whether the CANT_TELL retry was offered
(only ever to a test or build judge with its gate's re-run allowance
unspent), and the cycle's routing evidence for the verdict (the failing
output and
signature, or the rejecting review's feedback and finding identity). Every
value is stored uncut. A stop by a failed call or by an activity error
therefore already has the record. Each call first clears the run's record,
before it loads evidence or renders its prompt, so a call that stops there
leaves none; one write then replaces it. A record that cannot be written
whole -- missing routing evidence, or text that is not valid UTF-8 and would
not read back as handed -- is cleared, so it is complete or absent, never
partial and never an earlier call's, and a record that cannot be cleared
fails the call before launch for the activity's retry. Concern-triage and merge-gate judge calls record nothing.

**A test, build or review judge stop without a complete record says so.**
When such a stop is recorded -- by a failed call or an activity error alike --
the outcome writer reads its run's `runs.judge_inputs`. The row names the
stopped call (`judge_call`); if the record is absent, incomplete or written by
another call (an earlier call's, left when the stopped call's clear failed),
the `run_failed` row carries
`judge_inputs_unrecorded: true`, and the standing error states, as a fact,
that the judge's inputs could not be recorded, so Go runs the normal cycle.
The row names its judge (`judge`), which is how the writer tells a judge stop
from other failures. A concern-triage stop is never marked: it records
nothing by design.

**A run resumes at the judge from a recorded stop.** A run dispatched with a
test, build or review judge stop to resume from (`ResumeJudgeFromRun`, internal
workflow input, never a REST field; consumed by the run's first cycle and not
carried across continue-as-new) checks the branch in its first cycle, right after the
cycle context loads and before preflight runs. The check reads the stopped
run's `runs.judge_inputs` and requires a complete record; it resolves the
worktree and recomputes the branch head and base and the judge kind's branch
section through the helpers the judge call used, and the worktree's tree
identity. Head, section and tree must each be byte-equal to the record. On a
match the cycle runs the ordinary preflight, select and clarification check;
if select picks the micro-commit the judge ruled on, it skips concern triage
(itself a judge, whose failure or block would supersede the stop without
retrying the stopped judge) and calls that judge before attempt 1's
implement, build or test, through the same site as the stopped call (its
`adjudicate_<judge>` substage, reached from `clarification_check` by
`resume_judge_<judge>`; its bounds, failure handling and verdict routing). The judge is handed the recorded inputs unchanged, the
recorded whole test.log is written to the new run's `stages/test.log` so the
judge reads the same bytes, and the call writes a fresh record on the new run.
The CANT_TELL retry option follows the rule in force at the call, not the
record's: a resumed judge is never offered a re-run, since its run holds only
the recorded judge inputs, not the failing command to run again, so a request
for one is refused into the judge CANT_TELL question. The verdict routes as the
stopped cycle's would have, seeded with the recorded routing evidence: a test
REGRESSION, OBSOLETE or FIXABLE adds its history entry and continues into
attempt 1's implement, a build FIXABLE sets the directed retry, a review CARRY
sets the closed list, and a CANT_TELL blocks on the judge CANT_TELL question.
The loop budget is the new run's. A resumed judge that fails again stops as any
judge failure does, and its fresh record belongs to the new run. Otherwise --
no complete record, a moved head, a changed diff (branch section or worktree
tree), a worktree that cannot be read, or select picking another micro-commit
-- the run runs the normal cycle. A check that cannot run at all also leaves
the normal cycle to run, and its row gives the worktree as unreadable. The
check runs under the adjudicate stage's activity bound. Concern-triage stops record nothing and are never
resumed: their normal cycle reaches triage again before any implementation.
Merge-gate judge stops are never resumed. Each resume records one
`judge_resume` timeline row: "Resumed at the <judge> judge from the inputs
recorded at run <id>'s stop", or "Ran the normal cycle rather than resume at
the <judge> judge from run <id>'s stop: <reason>" (the branch head moved, the
diff changed, the worktree could not be read, the stopped run holds no complete
record, or select picked another micro-commit). Its data carries `judge`,
`stopped_run_id`, `outcome` (`resumed` or `normal_cycle`) and `reason`
(`head_moved`, `diff_changed`, `worktree_unreadable`, `inputs_unrecorded`,
`microcommit_changed`). A branch mismatch writes its row at the check and a
moved selection at select; the resumed row is written only when the cycle
reaches the judge, so a cycle that a clarification or a hold ends first
writes none. A row that cannot be written fails the run at the
stage it stands before (`preflight` for a branch mismatch, `select` for a
moved selection, `adjudicate` for the resumed row) before the judge or any
implement runs, so neither way on is taken unexplained. A branch section that cannot be read whole counts as
a worktree that could not be read.

**Who resumes, and when Go says so.** Only a plain Go (`hashd run`, the
`run` capability row's press) and a triggered run retry dispatch a resume,
and both through the same run dispatch. A Go carrying feedback, a
clarification answer, a triage waiver or approve-post-exhaustion never
resumes, and neither do the continuations of a plan split, an AC amendment or a reject, which change the plan, the requirements or
the guidance the record was taken under. The resume is dispatched when the
workstream's latest run failed at `adjudicate`, its `run_failed` row names the
test, build or review judge, it holds a complete record of that stopped call, and
the stop is still current: it is the latest run and failed, the stage is not
terminal and does not supersede run failures, and no later dispatch was
recorded over it.
The `run` row's note says "Go retries the <judge> judge if the branch is
unchanged since the stop." exactly when Go would dispatch the resume, and it
is derived from server records alone: reading availability never runs git.
The branch comparison is the resumed run's own check above, which runs the
normal cycle on a mismatch. A reset, a `reject --reset`, a replan or a
reject supersedes the attempt the judge was handed
yet leaves the failed run latest and current. Each advances the workstream's
`command_generation` in its own write, and the record holds the generation
its call was handed under, so a later generation retires the stop. A plan
edit that advances no generation (editing or skipping the micro-commit, a
replan that keeps the work) retires it through the
plan itself: the micro-commit must still be pending in the plan with the
title and description the judge was handed. A retired stop is no longer
noted or resumed, and the stopped run's record is kept as the evidence of
what its judge was given.

**CANT_TELL routing, the same in every autonomy mode:** a test, build or
review judge's CANT_TELL -- including the stand-in for a judge whose reply
could not be read -- opens the judge CANT_TELL
question (below, "Answering a judge CANT_TELL question") and the run ends
blocked through the blocked-CLQ exit, its `adjudicate` stage recorded
`blocked`. A judge that could not decide gets a person's decision, never a
re-plan or an unjudged approve.

**Two CANT_TELL forms: final, and with retry.** The implement loop's test and
build judges have two CANT_TELL forms. The final CANT_TELL asks a person.
CANT_TELL with retry is the same complete ruling plus a `retry` object whose
`quote` is copied verbatim from the failing output hashd captured: the
text that shows the same command may pass when it runs again. The prompt
renders the retry form (`retry_offered`) only when the call offers it, and a
call offers it only when all of these hold: it is the implement loop's test or
build judge; its run took the `judge-requested-rerun` workflow change before
the call; the
branch head the command failed at is known; and that gate's re-run at that
head is unspent. The fast commit check counts as the test stage. A red result
the pre-commit hook produced is not the test command's, names no gate stage
and is never offered a re-run. The review judge is never offered one. The
runner merge gate's judge has its own offer rule, on the `merge_gate`
allowance (Merge-Gate Recovery Decision, "The judge-requested re-run is the runner
merge gate's only automatic re-run"); resolve's verification recovery offers
none, and its CANT_TELL reaches the base-red stop or a repair-directed recovery
clarification (Merge-Gate Recovery Decision).

**The verbatim-quote check.** hashd checks only that the quote is present in
the failing output hashd captured, whole: the output the prompt shows whole
within the prompt section ceiling, or beyond it the capture its excerpt names
for the judge to search, never the framing the excerpt adds
(`adjudicate.EvaluateRetryRequest`): the quote is trimmed of surrounding
whitespace and the rest must appear as is, with no case folding and no
whitespace or line-ending normalization. hashd never interprets the quote or
classifies the failure. It refuses a request for one of four reasons: no
re-run was offered on this call; the request carries no quote; the quote is
empty once trimmed; the quote does not appear verbatim in the captured
output. A refused request is the final CANT_TELL: the question opens and
says why, with the judge's quote verbatim when it gave one. A request honored
while another ruling claimed the same allowance first is refused the same way.

**The re-run allowance.** Each gate stage has one automatic re-run per
workstream and branch head, a durable `gate_reruns` row (`runflow.ClaimGateRerun`;
the stages are `test`, `build`, and `merge_gate`, the runner merge gate's,
whose claim is keyed per judge call rather than per run and invocation). An honored request claims it with a conditional write
before anything re-runs, and the claim and its `gate_rerun_started` timeline
row land in one transaction. Nothing renews a spent head: not a server
restart, a workflow replay, a resume, a later attempt or a later run, and not
a reset back to an old head. A different head -- a new commit -- has an
allowance of its own. The claim is keyed by the run and the judge invocation,
so an infrastructure retry of the judge activity whose ruling claimed the
re-run continues that same re-run instead of calling the judge again, and an
overlapping attempt that asked a person first keeps its question instead.

**A claim that fails is a failed stop.** When the claim cannot be written,
nothing has re-run and the allowance stays unclaimed. The run ends `failed`
at `adjudicate`, titled `The judge-requested re-run of the <test|build> gate
could not be recorded`, with the head and the write's error in its
explanation; `hashd run` retries it.

**The judge-requested re-run.** Straight after the ruling, with no hold
boundary between them -- a hold there could let an edit land between the
ruling and the re-run -- the cycle stamps `rerun_test` or `rerun_build` and
runs the failing command once more under the test stage's activity bound
(`test_timeout`). It repeats the failed run exactly: the same argv (the fast
check's or the full check's, an automatic FIX's required verification, or the
build's), the fast check's touched-file list, the same project environment, at
the same head. No fetch, rebase, implement call, edit or staging runs before it, and a
test re-run runs no build or pre-commit hook; a moved head or a changed
project environment refuses it. The re-run's whole output is kept as its own
`test_output` record and its result as a `gate_rerun_result` timeline row
(`PASSED`, `FAILED` or `TIMED_OUT`, with the head and a link to that record);
the first run's record stays as it was. The result routes as the command's own:

- passes: the cycle continues exactly as after that command passed. A test
  re-run goes on to review (an automatic FIX's required verification still
  runs after it); a build re-run's pre-commit hook and tests ran in the same
  activity, and the cycle routes on their outcome as on any test stage.
  A command that fails after a passing re-run -- the required
  verification, or a pinned build verification after the build, including
  after a re-run that exited red only on baseline failures -- is not the
  re-run's failure: it takes the ordinary routing, and its judge is not
  shown the original output beside it. `TestStageResult.RerunVerdict` keeps
  the re-run's raw result and `RerunOwnsResult` says whether the returned
  result is the re-run's own.
- times out: the test stage's existing timeout case, the time-bound park or
  the failed run.
- fails: the same judge rules on the re-run's output directly, past the
  signature loop guard and the attempt exhaustion, which already let it rule
  once. It is offered no re-run, since the allowance is spent. `REGRESSION`,
  `OBSOLETE` and `FIXABLE` route to the usual repair; `CANT_TELL` opens the
  question with both outputs.

**Oscillation trigger (Tier 1 → 2):** when the *same set of failing tests*
repeats across consecutive adjudications, Tier 1 isn't converging, so the loop
escalates to the **partial breakdown** (Tier 2) — and if it already escalated for
this conflict, to the **human** (Tier 3). The signature is the set of
failing-test **identities** (test name + file), parsed from `test.log` and stored
on the `review_history` entry — deliberately *not* the raw output, which carries
per-run durations that would make an unchanged failure look different every run
(the bug that made the original guard a silent no-op). It mirrors the review
loop's `_review_blocker_set` identity comparison.

**Committed-breakage probe (before Tier 3):** once per signature, before the
human takes a repeat, the loop reruns the failing command at committed HEAD in
a throwaway worktree and reframes the implement prompt only when a current
failing-test identity is red there too. The command is the one that produced
the failure, with the argv it ran: the full check's, `fast_test_cmd` with the
fast check's touched-file set (the same `stages/touched-files.txt` and
`HASHD_*` variables) when that check produced it, or an automatic FIX's
required verification, which is handed no list. A list whose bytes no longer match the digest the
test stage recorded makes the probe inconclusive, and the failure goes on to the
human.

Two known limitations, both bounded: (1) the signature depends on the parser
extracting structured failures — output it can't structure yields an empty
signature and no *early* escalation, but `max_review_attempts` still caps the
loop and routes to the human gate; (2) the identity excludes the failure
*message*, so "same test, different assertion" counts as oscillation (the
observed livelock was the identical failure every iteration).

#### Build-Conflict Escalation (repeat signature → adjudicate → human)

Build failures ride the same escalation *machinery* at a different trigger
point: the judge runs on **signature repeat**, not per-failure as the test
path does — most first build failures are trivial implementer slips the loop
fixes in one pass, and judging every one would burn an invocation per typo.
```text
build red ─► signature (file + normalized message, NO line:col)
              │
              ├─ NEW signature ──────────► back to implement (plain retry, as always)
              │
              └─ SAME signature as the previous failure
                    │
                    ├─ judge already spent for this signature ─► human gate (blocked)
                    │
                    └─► adjudicate (build kind, read-only judge)
                          │
               verdict ──┼─ FIXABLE ──► ONE directed implement retry
                          │              (judge's 2-3 sentence direction rides the
                          │               retry prompt; same signature again ─► human gate)
                          │
                          ├─ judge call failed ─► failed: "The build judge could not run: <reason>"
                          │
                          ├─ activity deadline / infra exhausted ► failed (explicit retry)
                          │
                          ├─ CANT_TELL with retry, honored ─► rerun_build: the failing build once more
                          │     (passes ─► the stage's hook and tests; fails ─► this judge again)
                          │
                          ├─ CANT_TELL (final, or a refused retry), every mode ─► judge CANT_TELL question (human)
                          │
                          └─ other activity error ──► blocked (run ends, no approval)
```

The build judge (`prompts/build_adjudicate.md`, verdicts `FIXABLE` /
`CANT_TELL`) diagnoses WHY the error persists rather than classifying a
change-vs-test contradiction: it gets the compiler errors verbatim, the
commit task, and the recent-branch context (commits with the files each
touched, plus the changed-file list vs the default branch) — the evidence
needed to attribute a structural cause like a shared file clobbered or made
stale by an earlier branch commit. The test-conflict `adjudicate.md` premise
and verdict space (`REGRESSION`/`OBSOLETE` with `test_target` routing) do not
map to compile errors and are never fed them.

The signature (`BuildFailureSignature`, sibling of the test one) is the
sorted, deduplicated set of **file + normalized message** identities parsed
from compiler diagnostic lines — deliberately no line:col, since a failed
fix that shifts the unfixed error a few lines would change a
position-bearing signature and resume blind retries. Output with no
recognizable diagnostic lines yields an empty signature and the guard stays
inert (the plain retry loop and its attempt cap still apply).

There is deliberately **no tier-2 partial-breakdown leg** for builds: a
repeated identical compile error is structural and plan regeneration is the
wrong medicine — the ladder goes judge → human, with the judge's diagnosis
(not just raw compiler output) in the gate reason. A build judge whose agent
call failed is the failed stop the test-conflict section describes, titled
`The build judge could not run: <reason>`.

The build judge has the same two CANT_TELL forms as the test judge, under the
same offer rule, verbatim-quote check and refusals, with the `build` gate's
own allowance per branch head; its claim failure, re-run (`rerun_build`, the
build's argv and project environment at the same head), timeline rows and routing are
the test-conflict section's. A failed build re-run goes straight back to this
judge, past the signature guard: `FIXABLE` takes the one directed retry, and
`CANT_TELL` opens the question with both outputs.

#### Per-commit re-review: the reviewer resumes its own session (arbiter resume)

The per-commit reviewer is an **arbiter, not a designer**: it rules on
whether the implementation delivers working code aligned with the
requirements. Two mechanisms hold that boundary:

- **Round-to-round session resume.** Round 1 of a commit's review is a
  cold, full contextual review (`prompts/review_contextual.md`). Every
  later round for the same commit resumes the SAME reviewer session
  (`prompts/review_round_resume.md`): the reviewer re-reviews the diff as
  it now stands, verifies its own violations are gone, and flags what the
  new round broke. No prior-finding text is injected — the session already
  carries its own findings, and textual re-injection is the confusion
  channel PR #823 removed (models read history as current state). The
  resume prompt carries only this round's fresh evidence (what changed
  since the round that session last graded, build/test results, claimed
  fixes, implementer notes, human guidance) plus an anchoring guard:
  earlier remedy hints were optional — grade whether the violation is
  gone, not whether the suggestion was taken. The change evidence is a
  summary and never a diff body: the files that moved between the tree
  the session last graded and this round's, with per-file added/removed
  line counts; an explicit statement that this round grades the same tree
  the session last graded, when the two identities match; or an explicit
  statement that the prior graded state cannot be established, when it
  cannot — never an empty list standing in for either statement. When the
  session cannot resume (gone, or context exhausted) the round falls back
  to ONE pure cold review — never with prior findings as text — and
  records a `review_session_fallback` transcript event; a fresh-eyes
  round there is expected and the attempt budget absorbs it. Fresh
  holistic eyes are final_review's job, not the per-commit loop's.

  The logical stage stays `review`; execution uses `review_resume` and
  `review_resume_round.log`. The prompt row is written before its attempt
  dispatches, so it carries only what is known then: the prompt template
  and the requested `resume_session_id`. The response row carries the
  invocation's own `invocation_stage` and returned `session_id` -- from
  the invocation, not from the prompt template. Cold fallback records the
  cold invocation separately from the failed resume.

  Claimed fixes and notes come from the current `RunnerImplement` terminal
  result, carried in the `RunnerReview` activity input, never re-parsed from
  `implement.log`. Activity retries retain that input; the next implement
  attempt replaces it. Older activity inputs may lack the evidence:
  `implementation_evidence_present=false` records that absence, with no
  stale-log fallback. An empty supplied result is present but has no claims.

- **Findings are violations, not designs.** A finding's `text` states
  what is broken and why (mechanical one-endpoint instructions included);
  a design choice is not the reviewer's to impose — it rides the optional,
  explicitly non-binding `hint` field, which the retry relay renders as
  `(reviewer suggestion, optional: ...)`. The implementer may satisfy the
  violation any way it can defend; the resumed reviewer grades the
  violation, not the road taken.

Divergent findings across rounds — the reviewer finding NEW things — are
the loop's own convergence space: they run the full `max_review_attempts`
budget and park at the human gate on exhaustion. The exception is a finding
the reviewer tags `against: plan`: the code does what the description says
and the description is wrong, so retrying the implementer cannot converge.
A rejecting review carrying one goes to the review judge on that finding's
first appearance, before the implementer is retried, while the micro-commit's
intervention is unspent, whether or not its blocker set repeats the previous
reject (a plan-tagged nit can ride a repeated set). At the attempt ceiling
the call reserves one more attempt, as the implementer-objection call does,
so the judge's directed retry still runs. The call records the attempts it
left its verdict, so a run resuming at that judge continues as the original
would have. The judge sees each finding's tags as evidence; its verdict
routes as for a repeated blocker set. Once the intervention is spent
the reject takes the spent park below. A sub-threshold (soft-retry) approve
carrying the tag keeps its improvement round and asks no judge. The trigger
lives only in this per-commit loop: plan-tagged findings from the
whole-branch final review still land at `final_review_with_concerns`.

#### Review-Conflict Escalation (deadlock → adjudicate → human)

The unresolved-blockers repeats-guard (in the review reject branch) trips
when the SAME blocking finding set survives an implement retry — the
reviewer and implementer are stuck. That deadlock is the review judge's
seat: before parking, the loop asks the judge ONCE for a directed retry
against a closed list. The judge's charter is the operator's manual
remedy for a stuck review — a reject carrying a CLOSED fix list ("fix
exactly these, everything else is deferred, stop") — mechanized.

The guard compares blocking-finding text only. `diff_identity` records each
round's provenance and appears in `hashd show`, but does not affect the guard:
changed code with the same blockers can still be deadlocked. Repeated blockers
do not prove the review is stale.

Only the format retry's first redraft has an identity check. Before asking a
resumed session to restate its assessment, it compares the round's identity with
that session's last recorded identity. A mismatch or either missing identity
(no session row, unreadable reviews table, or round without an identity) forces
a cold round.

Ordinary resumed rounds may repeat an assessment without an identity gate.
The resume prompt's round-evidence section discourages stale repetition but
does not prevent it. Fresh or stale, a repeated blocking set reaches the same
deadlock comparison.

```text
review reject
     │
     ├─ judge already spent on this micro-commit (its durable intervention,
     │  in this run or an earlier one) ─► human gate naming the story, the
     │  micro-commit and every blocking finding still unresolved, new or repeated
     │
     ├─ a finding tagged `against: plan` (its first appearance, repeated set
     │  or not; at the attempt ceiling too, reserving
     │  the directed retry) ────────────────────────────────────► [one intervention]
     │
     ├─ blocking finding set REPEATS the previous reject (deadlock)
     │        ├─ no budget left ─► human gate ("unresolved blocker set repeated")
     │        └─ budget left ──────────────────────────────────► [one intervention]
     │
     └─ findings DIFFER, none tagged `against: plan` ─► the loop's own convergence
              space: retry with feedback until max_review_attempts, then human gate

implement stop declaring review_decline (implementer objection, judge unspent;
at the attempt ceiling too, reserving the directed retry) ───────► [one intervention]

[one intervention]: the micro-commit's single durable review-judge intervention
(review_judge_interventions), shared by all three triggers -- whichever reaches
the judge first spends it for the other two
              │
              └─► adjudicate (review kind, read-only judge)
                    │
         verdict ──┼─ CARRY ──► ONE directed retry against a CLOSED LIST
                    │            • the list is authoritative implementer guidance
                    │              (HUMAN GUIDANCE block — the manual-remedy channel)
                    │            • AND the judged round's reviewer grades EXACTLY that
                    │              list via the closed-list prompt (reject again ─► human gate)
                    │
                    ├─ judge call failed ─► failed: "The review judge could not run: <reason>"
                    │                        (never the human gate: no judge ruled on the diff)
                    │
                    ├─ activity deadline / infra exhausted ► failed (explicit retry)
                    │
                    ├─ CANT_TELL, every mode ─► judge CANT_TELL question (human)
                    │
                    ├─ REQUIREMENTS_CONFLICT | ARCHITECTURAL_DECISION ─► escalation question
                    │    (see "Requirements / architectural escalation" below)
                    │
                    ├─ PLAN_DEFECT ─► verdict gate at the agent-stop landing offering
                    │    only re-plan from the rewind commit and reject (see "Verdict gates")
                    │    ├─ an approved replan already acted on this micro-commit's
                    │    │  gate of this kind ─► replan.not_converged (no replan offered)
                    │    └─ the workstream's three approved replans taken
                    │       ─► replan.convergence_warning (no replan offered)
                    │
                    ├─ AC_CONFLICT | RULING_DEFECT | RULING_CONFLICT
                    │    ─► verdict gate at the agent-stop landing (see "Verdict gates")
                    │
                    └─ other activity error ──► human gate (fail closed: a judge
                                                we can't run can't bless a retry)
```

The review judge (`prompts/review_adjudicate.md`, verdicts `CARRY` /
`CANT_TELL` / `REQUIREMENTS_CONFLICT` / `ARCHITECTURAL_DECISION` — those
two covered under "Requirements / architectural escalation" below — and
the verdict gates `PLAN_DEFECT` / `AC_CONFLICT` / `RULING_DEFECT` /
`RULING_CONFLICT`, covered under "Verdict gates")
reads the per-round finding history (each round's verdict,
confidence, and findings with severities and the reviewer's `against` and
`class` tags) plus the current branch diff and
the story requirement, and rules which findings a competent reviewer would
genuinely insist on versus which are churn. `CARRY` returns that closed
list in `reason`; `CANT_TELL` (same literal as the other spaces, so the
routing reuses) means the rounds reflect a real product question, not
distillable churn. The test-conflict `REGRESSION`/`OBSOLETE` and
build-conflict `FIXABLE` verdicts do not survive in the review space.

The CARRY list threads to the implementer through the same
`review_feedback` slot the build ladder's FIXABLE direction uses
(`FormatReviewCarryFeedback`), so the closed list — not the last round's
raw divergent findings — leads the resume prompt. It is also stacked into
the HUMAN GUIDANCE block, which covers the fresh and FIX-cycle implement
prompts (where the retry `review_feedback` slot is not rendered). It
threads to the reviewer via a dedicated closed-list prompt
(`prompts/review_closed_list.md`, selected by a code-side mode flag on the
review stage). The closed-list reviewer's finding space is deliberately
narrow: (a) whether each carried finding was resolved, and (b) breakage
this round's own diff introduced — never a fresh audit. That reframe is
why it is a distinct prompt rather than the resume round: the deadlocked
session already failed to converge, so the judged retry gets a bounded
rubric instead.

The one-shot budget is one durable intervention per workstream and
micro-commit (`review_judge_interventions`), not cycle state: reviews
carry no signature to key on, unlike the build ladder. A judge ruling
spends it: a `CARRY`, or a `CANT_TELL` or escalation question. A failed
judge call, a deadline, an activity retry, and the judge-failure resume
completing the same call do not. Nothing restores it: not a retry, resume
or regenerate of the micro-commit, a new run, answering the judge's
question, an operator reject with guidance, a full or partial replan, or a
reset. Only deleting the workstream removes it. The select stage reads it
for the micro-commit it picks, and a partial breakdown for the micro-commit
it re-selects, so every cycle and run sees it, and each micro-commit has its
own. A `CARRY`, or the question that spent it, is recorded with it: an
activity retry of the ruling call whose completion was lost, or the
judge-failure resume of that stopped call, continues that verdict or waits on
that question without asking the judge again. The continuing call keeps the
holding call's judge-input record on its run (a resume records the stopped
one as its own), so a stop before its completion lands resumes the same
ruling.

Once it is spent the judge is not asked again on that micro-commit. A
reject, whether its blockers repeat or are new, parks at the review gate,
where approve ships the current diff and reject re-implements with the
operator's guidance. The reason's first line, which `gate_reason` keeps,
leads with the story id and names the micro-commit; every blocking finding
of the rejecting review follows whole on the park's blocked event and the
review stage note. A sub-threshold (soft-retry) approve parks at the human
gate rather than buying more rounds. An implementer objection takes the implement stop
without a judge call, and an auto-skipped implement still goes through
test and review.

A review judge whose agent call failed is the failed stop the test-conflict
section describes, titled `The review judge could not run: <reason>`. It never
parks at the human gate, where approve would commit a diff no judge ruled on.

#### Requirements / architectural escalation (the judge asks the human in plain language)

Some non-convergence is not churn the judge can distill into a CLOSED
LIST: the reviewer alternates because two standing constraints are
jointly unsatisfiable (each round's fix IS the next round's finding), or
because a structural decision has no precedent. Code bugs converge — a
fixed finding stays fixed; a requirements conflict oscillates. For these
the review judge has two elective, proof-carrying escalation verdicts on
top of `CARRY` / `CANT_TELL`:

- **`REQUIREMENTS_CONFLICT`** (operator label: *"insufficient /
  contradictory requirements"*) — two standing constraints collide.
- **`ARCHITECTURAL_DECISION`** — a non-obvious structural choice with no
  clear precedent.

Decision contract, in order (`prompts/review_adjudicate.md`):

1. **Honesty rule** (verbatim in the judge AND all per-commit reviewer
   prompts): a resolution that lies to the end user — a silent no-op
   behind a success message, a screen showing state that is not real —
   is never a valid way to satisfy a finding. If the only reading that
   closes every finding deceives the user, the findings are unsatisfiable.
2. First attempt one honest reading that satisfies every standing finding
   → **`CARRY`**: the judge resolves technical conflicts itself; it does
   not escalate a disagreement it can settle.
3. If none exists → walk up the authority hierarchy (see "Verdict gates")
   and rule an escalation or verdict-gate verdict, **proof required**:
   quote both colliding constraints verbatim and name each source (AC
   text, commit instruction, template copy, prior ruling, or `code`, a
   worktree path). A verdict whose proof is incomplete (fewer than two
   sourced constraints, fewer than two options, or no question) is
   downgraded to `CANT_TELL` — the fail-closed net.

On either escalation verdict the run **parks immediately at the human
gate in every autonomy mode** (no further FIX rounds), via the `finishBlockedCLQ` path — the driver opens a blocking clarification and
returns `Blocked`.

The clarification a human sees is **plain product language**: a concrete
end-user scenario, options as product behaviors with their trade-offs,
and an optional one-sentence judge *lean* placed after the options. The
question body carries no file paths, file:line, or symbol names — a
fencing heuristic rejects them; on a leak the judge gets **one** re-author
attempt (question only, `prompts/review_adjudicate_reauthor.md`), then a
safe generic question, never the leaky text. The mechanical findings and
the colliding-constraint proof ride below as evidence.

```text
escalation verdict (REQUIREMENTS_CONFLICT | ARCHITECTURAL_DECISION)
     │
     ├─ proof incomplete ──────────► downgrade to CANT_TELL (fail-closed net)
     │
     └─ proof ok
          │
          ├─ question leaks identifiers ─► one re-author ─► still leaks ─► generic question
          │
          └─► open blocking clarification (plain-language question + evidence),
              park at the human gate — ALL autonomy modes, no rounds 4/5
```

##### Verdict gates: the judge names the level that is wrong

Seen from the code, every defect reads as "the code contradicts the
description". The review judge walks up the authority hierarchy (code →
micro-commit description → acceptance criterion → prior operator ruling)
and, when the code holds, names the level that does not. Each such verdict
is a **verdict gate**: a hard stop at the agent-stop landing (`landStop`,
`StatusStopHumanGate`), in every autonomy mode, never a blocked
clarification. The ruling spends the micro-commit's one intervention like
any other.

```text
review judge verdict       record row kind          route
──────────────────────     ─────────────────────    ──────────────────────────────────────────────
PLAN_DEFECT            ──► plan_defect          ──► adjudicate.plan_defect     ──► agent-stop landing
                                                    (or a convergence stop, see "Replan convergence")
AC_CONFLICT            ──► ac_conflict          ──► adjudicate.ac_conflict     ──► agent-stop landing
RULING_DEFECT          ──► ruling_defect        ──► adjudicate.ruling_defect   ──► agent-stop landing
RULING_CONFLICT        ──► ruling_conflict      ──► adjudicate.ruling_conflict ──► agent-stop landing

REQUIREMENTS_CONFLICT  ──► requirements_conflict ─► blocked clarification ──► answer ──► AC amendment
ARCHITECTURAL_DECISION ──► question             ──► blocked clarification ──► answer ──► guidance
```

The judge walks in a fixed order, comparing siblings at each level, and
names the lowest level that contradicts while its parent holds; a level
that faithfully follows a wrong parent holds:

```text
code         the diff against this micro-commit's description
  │
description  against the code, itself, the criteria its `Criteria:` line names,
  │          and the sibling micro-commits' descriptions
  │
criterion    each criterion against the code, its sibling criteria, and its
  │          parent ruling through derived-from (`criterion_rulings`)
  │
ruling       each ruling against the code, itself and its sibling rulings;
             a criterion with no provenance has no ruling above it

lowest level wrong                        verdict
────────────────────────────────────      ─────────────────────
a description (any of its four errors) ─► PLAN_DEFECT
one criterion                          ─► AC_CONFLICT
two criteria against each other        ─► REQUIREMENTS_CONFLICT
one ruling                             ─► RULING_DEFECT
two rulings against each other         ─► RULING_CONFLICT
```

A verdict gate carries the escalation proof and its **walk record**: one
step per check, `{"level", "reference", "finding", "note"}`, the level one
of `code` / `description` / `criterion` / `ruling`, the reference the
micro-commit, criterion or ruling id checked, the finding `holds` or
`contradicts`. A `PLAN_DEFECT` also names `defective_microcommit_id` and
`defective_criterion_ids` (possibly empty). The stage admits it
(`reviewAdjudicationResult`, `server/internal/stages/adjudicate`) only
when, reading the judge's structured output alone -- never the worktree,
never the quoted text:

```text
verdict gate
     │
     ├─ proof incomplete (reason, question, ≥2 options, ≥2 sourced
     │  constraints) ────────────────────────────────────────────────────┐
     ├─ walk missing, out of order, or skipping a level ─────────────────┤
     ├─ named level not contradicting (two rulings for RULING_CONFLICT; │
     │  the named micro-commit for PLAN_DEFECT) ─────────────────────────┤
     ├─ a level below it not holding ────────────────────────────────────┼─► CANT_TELL
     ├─ its parent unchecked or contradicting (for a contradicted        │   (fail-closed net)
     │  criterion: any ruling it derives from; for a PLAN_DEFECT: any    │
     │  criterion it names) ─────────────────────────────────────────────┤
     ├─ a `no ruling above` ruling step for a criterion that has         │
     │  derived-from rulings, or for no criterion of the chain ──────────┤
     ├─ PLAN_DEFECT naming a micro-commit not in the live plan, or a     │
     │  criterion not among the live criteria ───────────────────────────┘
     │
     └─ admitted ─► question fenced like an escalation's (one re-author, then
                    a generic question naming the level, offered with the
                    gate's two verbs as its options) ─► the driver below
```

A contradicted criterion's parent is its own: every ruling it derives from
is checked and holds; a holding ruling of another criterion does not count.
Likewise every criterion a PLAN_DEFECT names is checked and holds, at the
stage and again where the gate's record is written.
For a criterion no ruling derives from, the parent check is met by a
ruling step that names the criterion as its reference, holds, and carries
the note `no ruling above`.

The driver keeps the verdict → kind → code table beside it
(`runflow/adjudicatedriver.go`) and writes a gate only for a run whose
pinned stop routing lands one (`AgentStopLanding`); a run pinned before it
asks a person as a CANT_TELL instead. A record is admitted only with the
escalation proof (a question, two or more options, two or more sourced
constraints) and a walk showing the named level is the lowest one wrong:
every level below it checked and holding, the level itself contradicting,
and the level above it checked and holding (a ruling has none above). What the workflow lands is the
server's own reading of the record holding the micro-commit's intervention
(`runflow.HeldVerdictGate`), never the stage's report of it, and it routes
on that stop's failure code, its class and retry policy from the failure
catalogue: terminal with no retry lands the stop. The record row is
non-blocking and answered by no one: its question and options are the
judge's, and its data keeps the judge's verdict, reason and lean, the
constraints quoted verbatim with their sources, the walk it took (each
level, the reference checked, holds or contradicts, a note), and for
`PLAN_DEFECT` the micro-commit and the criteria it names, kept as captured
beside the judge reply it links. The clarification reads serve it
and show the evidence rendered from the typed record. It stands while the
workstream is parked at its gate, the parked stop naming it: no answer is taken on the workstream
then, no question attention or question alert is raised for the record,
and it holds no question alert standing (the park's own state change is
the gate's), and every surface says the gate resolves it. Every exit from
the gate -- approve, reject, replan, reset or close, with the run parked
or its workflow gone -- supersedes the record the park stood on (the one
its stop Diagnostic names) in the exit transition itself, beside the
park's run row, with the record's event, published only once that
transaction commits; so the continued run's own questions are answerable.
The gate's verbs that leave the workstream parked (skip, edit commit, add
commit, feedback; a PLAN_DEFECT gate withholds them, see "The PLAN_DEFECT
gate" below) are acting at the gate too: each supersedes the same record
in its own write, beside its CAS, with the record's event published once it
commits. The record keeps the operator's gate action, the verb's trigger, as
`superseded_by_gate`.
Leaving any other gate resolves no verdict record: an owed record of
another micro-commit stays owed. A live approve or reject commits the
run row's reopen in that same transaction. A refused orphan continuation
restores the gate, its record and the park's run row in one transaction.

A record whose gate never formed -- the park failed, or the run stopped
after the record was written -- is **owed**, not retired: it holds the
micro-commit's spent intervention, so retiring it would let the next
rejection park as an ordinary review gate whose approve ships the diff.
The micro-commit's next run lands the owed gate from the record at select,
before any work. Until then the record takes no answer of its own and
holds no other question. A reset leaves it too: it is of the requirements,
not the discarded work, and a reset from the gate retires it in the exit
transition, so a reset that fails before the move leaves the gate whole.

The stop's Diagnostic is titled with the level found wrong and its
reference (the micro-commit, the criterion id, the ruling id); its
explanation is the contradiction the judge found. At an `AC_CONFLICT`,
`RULING_DEFECT` or `RULING_CONFLICT` gate the actions are the agent-stop
verbs: approve re-runs the micro-commit once a person has changed that
level, reject re-runs it with guidance. A `PLAN_DEFECT` gate offers only its
two actions (below). The park's reason leads with the story's current
label. Nothing rewrites a criterion or ruling, and nothing starts a
derivation or replan by itself. An activity retry whose completion was lost
lands the same gate again from the held row.

While a `plan_defect` record stands at its gate, the workstream detail read
and the snapshot serve its **rewind point** as `plan_defect_gate`
(`plan.PlanDefectRewind`, read from the current plan's `Criteria:` lines and
the record's micro-commit and criteria); an owed record serves none:

```text
rewind commit   the earliest commit in plan order whose `Criteria:` names a
                criterion the judge named, or the defective commit if that
                comes earlier; with no criteria named, the defective commit
full replan     the rewind commit is the plan's first selectable commit
discarded       the rewind commit and every later one, id and whole title,
                by the partial replan's own rule (`plan.Rewound`)

limitation      criteria named, and a commit up to and including the
                defective one has no `Criteria:` line ─┐
                the defective commit's line is         ├─► no rewind commit,
                `Criteria: none (<reason>)` ───────────┘   no fallback: a
                                                            sentence naming
                                                            that commit
```

The asymmetry is deliberate: a `REQUIREMENTS_CONFLICT` answer enters the
acceptance-criteria amendment workflow below, while an `AC_CONFLICT` is a
hard stop with no amendment path. The criterion is changed by a person,
outside the run, before approve.

###### The PLAN_DEFECT gate: re-plan or retry

While a `plan_defect` record stands at its gate, the gate offers exactly two
actions (a convergence stop offers no replan, see "Replan convergence" below), on the replan and reject routes, and withholds the verbs
that would carry the work on against the description the judge found wrong.
One predicate (`reqs.ParkedPlanDefect`) decides both the rows in
`available_actions` and the endpoints' refusals:

```text
PLAN_DEFECT gate (awaiting_human_review, its plan_defect record standing)
     │
     ├─ replan ── "Re-plan from COMMIT-xxx" (not at a convergence stop)
     │              ──► partial replan from the rewind
     │              commit, discarding it and every later commit
     │              (the rewind commit is the plan's first ─► the note says it
     │              is a full replan)
     │              (limitation ─► "Re-plan from a commit you choose", the
     │              limitation sentence as the row's note)
     │
     ├─ reject ── "Judge is wrong – retry with guidance" ──► re-run the
     │              micro-commit with the guidance
     │
     ├─ withheld: approve, skip, edit commit, add commit, feedback
     │              row: unavailable, its reason naming the two actions
     │              endpoint: 409 `verdict_gate.plan_defect`, nothing changed;
     │              skip, edit commit, add commit and feedback refuse again
     │              inside their own write transaction
     │
     └─ unchanged: close, reset, pause, the clarification rows
```

The ordinary stop's next steps, and those of an answer refused at the gate,
are the same two actions (`runflow.PlanDefectNextSteps`, from the rewind the landing
derives from the plan): `hashd replan <ws> --project <project> --from-commit
<rewind commit>`, which lists what it discards and asks to confirm, and
reject with guidance. Under the limitation the replan names a `<COMMIT-ID>`
placeholder and the explanation adds the limitation sentence and that the
operator chooses the commit.

A replan run while the record stands, from any commit, records the gate it
acted on on its approved-replan record (see "Approved-replan record"):
`replan_gate_microcommit_id`, the micro-commit the record names by plan ID,
and `replan_gate_kind` `plan_defect`. The row's `microcommit_id` stays NULL,
so its feedback stays workstream-wide guidance. The exit transition that
supersedes the record (`replan`) also sets the two facts as the workstream's
pending replan gate, in the same transaction, and the approved-replan record
takes and clears them. A replan whose record fails after that exit therefore
still names the gate when its re-run, no longer at the gate, writes the
record. Any other exit from the gate, a reset or a run dispatch clears it:
each supersedes that re-run, so a later replan acting on no gate never
inherits it. A run whose start the engine refuses ran nothing, and its
rollback puts the pending gate back. A replan with no gate standing, including one where the record is
only owed, records neither.

The verdict record reaches the regenerating breakdown. The run dispatch
reads the pending approved-replan record's gate and loads the workstream's
newest `plan_defect` record naming that micro-commit and resolved by
`replan`. The run carries the record to the breakdown, a full one and a
partial replan's regeneration alike. The breakdown shows it whole: the
judge's reason, its lean, the constraints quoted with their sources, the walk
and the criteria the record names. It appears in its own section labelled as
the review judge's verdict (`include_breakdown_judge_verdict.md`), apart from
the operator's REPLAN GUIDANCE or regeneration feedback. The operator's
feedback row keeps exactly their text. The verdict is spent with the replan
it rode on: a retired replan's breakdown runs without it. A newer replan
acting on no gate also carries none. Nothing cuts the record. The agent's
declared prompt input limit (`prompt_input_limit_chars`) is measured on the
whole prompt before launch, so an oversized one is refused with the
`agent.prompt_too_large` Diagnostic rather than sent in part.

The gate waits for a person. It has no leave-parked action: every verb that
would act while staying parked is withheld, so the workstream stays at
`awaiting_human_review` until someone re-plans, rejects, resets or closes.
Nothing acts at it automatically in any autonomy mode: the agent-stop
landing parks in every mode without consulting the gate decision, and no
autonomy path approves a stop.

###### Replan convergence: two limits on approved replans

Approved replans can loop: the regenerated plan fails the same way, the
judge proposes again, and each round discards landed work. Two limits bound
it (CLQ-129..132). Both are derived on read from the workstream's
approved-replan records (`runflow.LoadReplanConvergence`, see
"Approved-replan record"); nothing else is stored, no setting changes them,
and rows from before approved replans were recorded count toward neither.
Both are independent of the merge gate's one automatic FIX per story: that
allowance counts neither, and neither counts it.

```text
limit            counts                                     keyed on
───────────────  ─────────────────────────────────────────  ──────────────────────────────
per micro-commit approved replans that acted on a gate      the defective micro-commit the
                 (replan_gate_microcommit_id + _kind)       record names, by plan ID, and
                 -- one is allowed                          the gate kind, matched per kind
workstream-wide  every approved replan, of any origin or    the workstream
                 gate kind -- three are allowed
```

The per-commit limit is keyed on the micro-commit the plan_defect record
names, not on the micro-commit whose judge ruled: a micro-commit's spent
judge intervention survives a replan, so a repeat proposal comes from a
later commit's judge naming a commit an earlier approved replan acted on
(the judge rules COMMIT-3 defective, the operator rewinds from COMMIT-2,
and after regeneration COMMIT-5's judge names COMMIT-3 again). It matches
the plan ID, so a regenerated commit reusing the ID matches. A replan that
acted on no gate counts only toward the workstream limit. Today only
PLAN_DEFECT gates propose a replan, so `plan_defect` is the one kind the
per-commit limit sees; it is counted per recorded kind.

The server rebuilds the stop the workflow lands from the record
(`runflow.HeldVerdictGate`), so both landing paths -- the judge's report and
an owed record at select -- read the limits there:

```text
PLAN_DEFECT verdict gate rebuilt from its record
     │
     ├─ an approved replan acted on this micro-commit's gate of this kind
     │    ─► replan.not_converged          (checked first: wins when both hold)
     ├─ the workstream's approved replans reached the workstream limit
     │    ─► replan.convergence_warning
     └─ neither ─► adjudicate.plan_defect (the ordinary gate, unchanged)
```

Both codes are terminal with no retry, so either stop lands at the
agent-stop landing (`StatusStopHumanGate`) in every autonomy mode: it never
retries, abandons or continues the run. The plan_defect record still
stands, so the gate withholds the same verbs, and the micro-commit's spent
judge intervention is untouched. The stop's title leads with the
workstream's story ID and says to reject the micro-commit with guidance
instead of replanning. Its explanation says the plan has not converged,
naming the micro-commit the judge found defective again (or after the
approved replans), and adds every approved replan, oldest first: the
micro-commit it rewound from, or a full replan, and when it was approved.
Neither names a count, limit or allowance as its reason. Its next steps are
the workstream read and reject with guidance; it offers no `--from-commit` replan.

This partial replan always needs a person, while the test-conflict partial
breakdown may apply unattended in gatekeeper and autonomous modes. The
partial breakdown only rewrites the uncommitted tail's tasks against
requirements it cannot reach, and never touches committed work. The
PLAN_DEFECT rewind can discard landed commits, and rests on the judge's claim
that a description is wrong. Accepting that claim, or overruling it with
reject, is the decision the gate exists for.

##### The answer amends the acceptance criteria (REQUIREMENTS_CONFLICT only)

A ruling that contradicts the record must become the record: if the story's
acceptance criteria still say the thing the human just overruled, every
later prompt carries two contradicting authorities (stale AC + overriding
ruling) — the exact fuel of the oscillation the judge exists to stop. So
answering a `REQUIREMENTS_CONFLICT` clarification turns the ruling into the
minimal acceptance-criteria edits, human-confirmed.

The escalation clarification is stamped kind `requirements_conflict`.
`ARCHITECTURAL_DECISION` keeps the default `question` kind and never enters
this path — its answer rides the per-run guidance channel
(`HumanFeedback` → the HUMAN GUIDANCE prompt block), never an AC edit.

The flow rides the `breakdown_proposal` idiom — a clarification KIND that
selects specialized handling on the `/workstreams/{id}/answer`
endpoint, so no new command and no new REST surface:

1. **Ruling → derive.** Answering the `requirements_conflict` clarification
   dispatches `AcAmendmentDeriveWorkflow`. A read-only judge-family agent
   stage (`prompts/ac_amendment_derive.md`, `server/internal/stages/acamend`)
   reads the question, the ruling, and the story's current acceptance
   criteria and emits the MINIMAL edits. The run stays parked throughout —
   never resumed mid-derivation.
2. **Minimality validator.** The deriver declares the criterion indices it
   targets; the server applies only those operations to the original list
   (untouched criteria stay byte-identical by construction) and rejects any
   operation outside the declaration, a double-touch, or an empty edit. A
   rejection — or an empty delta (the ruling maps to no AC change) — skips
   the proposal and resumes guidance-only, with an operator message when it
   was a validation failure. Authored text is never rewritten on a guess.
3. **Propose → confirm.** A valid, non-empty amendment posts an
   `ac_edit_proposal` clarification whose body is the exact per-criterion
   diff plus the consequence line. The deriver ran outside any reservation, so the
   insert rechecks what apply checks, under one story reservation. As at
   apply, a requirements conflict already resolved posts nothing, and
   criteria that no longer hash to the base the deriver saw close the
   conflict superseded and resume guidance-only with the ruling plus a
   note. A story no longer linked to the workstream, or whose content is
   locked outside implementing, closes the conflict superseded with no
   resume; apply instead refuses those with no write and leaves its
   proposal pending. A superseded close stores the ruling verbatim
   with the reason, since it is the ruling's only record. The recheck holds
   no story ownership: the hash and stage checks are the whole fence.
4. **Apply, then resume.** "yes" dispatches `AcAmendmentApplyWorkflow`,
   which applies the edits under the **`pm:{project}` singleton** (answer-
   driven story mutation, serialized exactly like an edit — never a raw
   write) and re-validates against the current story first, so a concurrent
   edit that invalidated the diff falls back to guidance-only instead of
   applying a stale delta. No acceptance-criteria write happens under a live
   worker (the #1408 liveness busy-guard). Then the run resumes with the
   ruling as guidance. Amend first, resume second — never the reverse. "no"
   resumes guidance-only with the ruling.

Only story acceptance criteria change; SPEC.md and REQS.md are untouched.

```text
answer requirements_conflict clarification (the ruling)
     │
     ▼  AcAmendmentDeriveWorkflow — run stays parked
  deriver agent → minimal AC edits → validate (declared indices only)
     │
     ├─ empty / invalid ─► resume guidance-only (ruling [+ note]); no proposal
     │
     └─ valid ─► insert-time recheck (one story reservation)
                     ├─ source resolved → nothing
                     ├─ criteria drift → resume guidance-only (ruling + note),
                     │                   then close superseded; succeeded result
                     ├─ workstream unlinked / content locked outside implementing
                     │                 → close superseded, no resume; declined result
                     ▼
                 post ac_edit_proposal (exact diff + consequence line)
                     │
                     ├─ "no"  ─► resume guidance-only (ruling)
                     │
                     └─ "yes" ─► AcAmendmentApplyWorkflow
                                    │ pm:{project} section: re-validate → apply
                                    ├─ live-worker → close proposal, no write, NO resume
                                    │                 (the live run is the run)
                                    ├─ drift/invalid → resume guidance-only (ruling + note)
                                    └─ applied → resume with the ruling as guidance
```

#### Answering a judge CANT_TELL question (each answer runs a command)

A test, build or review judge's final CANT_TELL in the implement loop asks a
person, in every autonomy mode, through one blocking micro-commit
clarification of kind `judge_cant_tell`; the run ends blocked until it is
answered. A parsed judge's suggestions are the stored numbered choices, in
its order. Each choice explicitly runs the normal implementation cycle with
that suggestion and the operator's note as guidance. No command is inferred
from model text. When the reply supplies no usable suggestions, the fallback
choices below name their commands:

| # | Option | Command |
|---|---|---|
| 1 | run it again | `hashd run`: the micro-commit's normal cycle |
| 2 | it is a real bug | `hashd run`: the implementer fixes the code against the failure or the review findings |
| 3 | the test is outdated | `hashd run`: the implementer updates the test (test judge only) |
| 4 | re-plan the rest | `hashd replan`: the note, when given, is the replan feedback |
| 5 | give up | `hashd close`, with no force and no kept branch |

The build and review fallback lists omit the test-only choice. Historical
pending questions retain exactly their stored command choices; any saved
judge suggestions are unnumbered context, labelled as such by the server.

A `hashd run` pick saved on a question blocking a FIX bound undone to the
story's merge-gate record keeps a plain `hashd run` offered from a merge-ready
or PR state while that FIX stays undone, so a hand-off the answered run's
select refused can be run again in place (Merge-gate recovery).

**What the question shows.** The headline names the test, build or review
failure. The body (`runflow.EscalationEvidence`) carries:

- the micro-commit and run header;
- the judge's tier: it ruled CANT_TELL, or it replied but its reply could not
  be read as a verdict (a judge that could not run asks no question: its
  failed call is the failed stop above);
- the failing-test summary, bounded as every escalation's is;
- the judge's reason, with its question and choices presented once;
- where to read the judge's complete reply: the `adjudicate_response`
  transcripts row the driver records beside the call's prompt row, by its
  run-pinned reference, and `hashd log <ws> --transcript`. The same row id is
  the question's `data.output_transcript_id`, so the blocked stop's standing
  record (the question) carries it as `output_transcript_id`. A reply that
  could not be stored is said to be missing;
- when the judge asked for a re-run and hashd refused it (the four refusals
  under Test-Conflict Escalation, or the allowance claimed by another ruling):
  why, and the judge's quote verbatim when it gave one;
- full test/build output references, including the original capture before a
  re-run, beside the failing-test summary and truncated excerpt.
  Review findings remain whole. Later prompts also replace old recorded
  full-log sections with run-pinned references, without rewriting history.

A full reset supersedes pending test-judgment and merge-gate recovery
questions about the discarded work, retaining other questions and answers.

A refused retry and a failed re-run both reach this question; its answers and
their routing are the same as for any CANT_TELL.

**Picking an option.** The answer is the one answer string every answer route
already takes. Ignoring case and surrounding whitespace, it starts with an
option's listed number or its label, followed by nothing, whitespace, `:` or a
newline. Everything after the pick is the note. The number always selects
the displayed option at that position; an out-of-range number is refused.
The saved answer is the picked option as listed, then the note; the raw pick
is kept as `answer_selection` (`reqs.PickCommandOption`).

```text
hashd answer <ws> "<pick>[: note]"  or  answer by clarification id
   │
   ├─ another clarification pending too ─► 409 answer.judge_cant_tell.mixed (names them), nothing saved
   ├─ picks no option ──────────────────► 400 answer.judge_cant_tell.no_pick (lists "N. label"), nothing saved
   │
   ├─ run ────► `hashd run`'s path; the run carries the answer and saves it once it starts
   ├─ replan ─► `hashd replan`'s path (note = feedback); the answer is saved once the replan succeeded
   └─ close ──► `hashd close`'s path; the answer is saved in the close's own transaction
         │
         └─ command refused ─► that command's own Diagnostic; the question stays pending
```

The workstream answer and the answer by clarification id both take it this way: the by-id route takes the project lifecycle lock,
admission and the linked story's owner guard, then runs the same pick and
command. Neither saves the answer without its command, and a command's own
guards and refusals apply as when it is run by hand. A run that resumes a
held run instead of starting one does not carry the answer: it is not saved,
and the response says so. hashd never answers this question itself, and
`hashd run`, `hashd replan` and `hashd close` issued directly keep their
ordinary handling while it is pending.

#### Commit rejection carryover (a refusal the next run is told about)

A commit refusal preserves the rejected micro-commit and full diagnostic.
The next attempt selecting that same undone commit receives the latest
unresolved rejection, on fresh and resumed paths. A missing, damaged or
mismatched evidence record fails delivery; infrastructure read errors retain
their retry policy. Other commits and done/removed plan entries do not inherit it.

A deadline kill before a verdict is `deadline_unjudged`, not a new refusal;
it does not supersede an earlier rejection. An `operator_action` obstruction
must be reported blocked if still present, not cleared by deleting locks,
editing workflow-owned files or bypassing hooks.

Landing the commit retires that commit's rejection context, including crash
recovery. Reset, replan and partial-breakdown replacement retire all affected
context because reused IDs may name different work. The original outcome and
evidence remain immutable. Merge failures likewise retain complete evidence;
missing evidence persistence is disclosed rather than inventing a reference.

A recognized lint refusal of the `git commit` invocation, with the work still
uncommitted and its complete evidence retained, selects automatic repair: the
same run re-enters implement for the same micro-commit, and test, review, the
human-gate decision, qa_gate and commit run again. Each pending micro-commit
gets one automatic repair. Replay, restart, continuation, gate re-entry and
manual retry do not refill it; reset, replan and partial-breakdown replacement
renew it. Every other commit failure, and any refusal after the repair is
spent, ends the run failed at commit with the manual recovery steps; a
refusal after the repair is spent also records that the repair was already
used.

See [storage and delivery details](docs/ARCHITECTURE.md#commit-and-merge-rejection-evidence).

#### Agent-stop landing (a stop that is not a question)

A stop with nothing to commit and nothing to answer is not a failure and
not a question — it is a run that needs a human to look. Two implementer
stops, four judge stops, one test-ladder stop, one partial-breakdown stop,
three merge-gate stops, the merge gate's time-bound kills and the test
stage's time-bound kills land here:

- **The questionless implementer stop** — an extracted blocking clarification
  keeps the question-and-answer route. Otherwise, a blocked status
  may declare `review_decline` with the exact current finding text and the
  implementer's reason. hashd matches this structure to the micro-commit's
  current rejected review; it never infers disagreement from prose. A valid
  decline enters the review adjudication first, with the complete
  review, objection, governing instructions and stopped workspace evidence.
  CARRY supplies the single directed continuation and closed-list
  review; a ruling needing a person shows the ruling through the human-decision route. Judge failures remain failures, not rulings.
  A declared stop with neither a question nor a valid decline receives one
  automatic continuation: continue the same work or ask in the question
  format. Workflow replay and activity retries do not replenish it, and it is
  the cycle's only one: a turn that made no changes (below) spends the same
  continuation. Another such stop parks, leading with the implementer's own
  reason: the park's event reasons and `gate_reason` carry the bounded
  summary line, and the complete stop message is the park's recorded
  Diagnostic, whole on the blocked event row and the run row's standing
  record. Existing park actions re-run the
  same micro-commit, optionally with guidance; they do not commit stopped work.
- **The exhausted implement ladder** — the session resume missed, the
  fresh fallback attempt ran, and what the agent returned fits no
  classification the stage can act on. (Nothing parses a status here:
  the implement contract's status payload is only read on a SUCCESS
  classification, and this landing is decided by which classification
  arm the failure fell into.) Its park cause is that classification's
  own title (`<agent> returned unusable implementation output`) and its
  body is the raw output the driver captured.
- **The concern-triage oscillation** — the triage judge found the
  commit's review or fix history going in circles and promoted the
  concerns it keeps returning to. Its park cause is `Concern triage
  detected an oscillation` followed by the one-line summary of
  the first three promoted concerns; its body is that summary followed
  by every promoted concern, in the order the judge returned them. Approve and reject at this park each **waive the
  oscillation check for the next cycle only, and only for the stopped
  micro-commit**: that cycle re-runs the same micro-commit over the same
  review history, and without the waiver its triage stops it again. The
  cycle after it, and every later micro-commit, runs triage normally --
  including a micro-commit the next cycle selects because the stopped
  one was skipped at the park. The waiver crosses continue-as-new and
  orphan recovery (the run row's `stop_origin` and `microcommit_id`,
  below).
- **The build judge's three human-gate exits** — the same compiler
  failure repeated and the build-conflict judge was called in:
  - it returned a verdict the ladder does not recognize: `repeated build failure needs a human decision`;
  - it ruled FIXABLE but the attempt budget is spent: `build failure is
    fixable but the attempt budget is exhausted`;
  - the identical failure persisted after its one directed retry:
    `identical build failure persisted after the judged retry (<n>
    attempts)`.

  That line is the park cause's title, and the body is the judge's whole
  diagnosis or direction (when it gave one; for the third exit, the
  direction the judged retry ran on) followed by the build failure output
  the ladder was acting on, so the cause of the first two reads as the
  old blocked reason did. The first two record the stop on the `adjudicate` stage as
  `blocked` (the judge ran and ruled); the third on the `test` stage as
  `failed`. A judge that could not run keeps
  its failure: an infrastructure interruption ends the run `failed`, a
  failed judge call or a judge activity error ends it `failed` under `The
  build judge could not run: <reason>`, a driver precondition's `FailureTitle` keeps its fail-closed
  blocked exit, an older recorded deadline outcome keeps its deadline
  failure (older histories replay the deadline park), and a ruling that
  raised a clarification keeps `finishBlockedCLQ`.
- **The test ladder's tier-3 exit** — the same tests failed again after
  the plan tail was re-derived, and the committed-breakage probe either
  found them green at HEAD or its one self-heal retry for that failure
  was already spent. Its park cause is `identical test failure persisted
  after re-deriving the plan (<n> attempts)`, and its body is the whole
  failing test output the ladder was acting on (the formatted failure,
  or the raw test output when there is none). It records the stop on the
  `test` stage as `failed`. The self-heal retry still
  continues the loop, and the attempt-budget exit still ends the run
  `failed`.
- **A partial breakdown that blocked with no clarification** — the
  test-conflict escalation could not re-derive a usable plan tail (the
  agent errored, refused, or returned no commits), its re-derived tail
  was refused by the splice, or the tail came back empty, and the
  clarification it raises for a human was not created. Its park cause is
  `Partial breakdown <conclusion>` (`could not re-derive a usable plan
  tail`, `could not apply the re-derived tail safely`, or `re-derived an
  empty plan tail`), and its body is the escalation's own reason, whole:
  the agent's error or refusal reason, the splice's refusal, or the
  empty-tail text. It records the stop on the `breakdown` stage as
  `blocked`.
  A block that did create its clarification keeps `finishBlockedCLQ`, the
  supervised plan-review pause keeps its plain blocked exit, and an
  escalation that could not run (an activity error, a deadline, a forced
  or cancelled stop, or no outcome at all) keeps its failure.
- **The merge gate's three agent-output stops** — the run's merge gate
  (the all-complete leg, not the cycle) stopped on what an agent itself
  produced:
  - the story's one automatic FIX failed: generation errored, did not
    produce exactly one valid FIX (an answer its parse rejects is asked
    for once more, as the breakdown's is, before it counts), or produced one the bind admission
    refused (`Merge-gate automatic FIX generation failed`, `... did not
    produce one valid FIX`, `Merge-gate automatic FIX was not bound`).
    The body opens with one line naming the verdict, what failed and
    what generation made of it (`Merge gate failed: adjudicator ruled
    <VERDICT> on <X>; automatic FIX generation produced no FIX`, X the
    first failing test the test-output parser names and how many more,
    else `build` or `tests`). The verdict leads so the park's capped
    one-line reason always keeps it. Then every failing test name, the
    failure the FIX was generated against (command, revision, base
    comparison and recorded output), the adjudicator's verdict and
    reason, what generation returned (its error, the empty answer or the
    refusal) whole, and the run-relative stage log pointers: the failing
    leg's log and `stages/fix_generation.log`. Without the agent-stop
    landing the same failure parks at `merge_test_failed`: its reason is
    that lead line and the next steps, and its blocked report is this
    record and the next steps whole. A reason past the bus's
    500-character bound is never cut: it names the verdict and outcome
    and states that the failing tests and next steps did not fit and are
    in the report;
  - a build that passes on base and fails on the story revision, which
    the adjudicator did not rule FIXABLE (`Merge-gate build break on the
    branch was not ruled fixable`). The body is the judge's whole reason,
    the base comparison and the recorded output;
  - verification still failing once the story's automatic FIX allowance
    is spent, when a FIX is bound to it or the runner's claim that spent
    it recorded a failed FIX generation (`Merge gate failed: <X>`, X the first failing test the test-output parser names, else `build` or `tests`). The body is the command, revision and recorded output. A claim with no recorded generation result keeps
    `merge_test_failed`.

  Bodies carry the output whole, not the park report's 60-line tail. The
  gate announces no blocked of its own for these (the park is the one
  announcement), still writes its `merge_gate_result` and
  `fix_generation_result` rows, clears the `merge_gate` stamp so the
  `no_active_work` verbs pass, applies no merge-gate exit state, and
  hands the stop back to the run loop, which parks it with `stop_origin =
  merge_gate`. Every micro-commit is done there, so **approve re-runs the
  merge gate unchanged**: a plain continue, whose next cycle implements a
  micro-commit an operator added or reopened at the park first, and
  otherwise re-runs the gate on the branch as it stands. The FIX
  allowance is not restored. Orphan approve does the same: an
  `agent_stop` row dispatches a plain run. **Reject appends one FIX
  micro-commit** whose description is the operator's `-f` guidance, the
  same way the post-completion and PR-state rejects add theirs
  (`microcommit_added` from operator guidance, `plan_changed`), and the
  run implements that FIX before the merge gate runs again, with the
  allowance still spent. The guidance travels in the FIX alone: the
  signal, or orphan recovery's plain run, carries no feedback, and no
  rejection guidance row is filed. Reject's meaning follows the stop's
  origin, not whether the plan is complete. A live park appends the FIX
  together with the expiring pending-decision marker and both records,
  in one write, with the workstream still parked, and then signals; a
  signal the engine definitely refused takes FIX and marker back in one
  write. While the marker stands a re-issued reject is refused. After
  it expires the FIX's records identify it, wherever add-commit has
  since put other commits: while it is undone, a reject with the same
  guidance delivers it rather than appending a second, whether the run
  is live or has closed, and a reject with different guidance is
  refused, naming that FIX. An orphaned park places the
  FIX the same way, moves to `active` through the reject trigger and
  dispatches one plain run; a refused dispatch takes the FIX back, puts
  the park and its run row back and announces the return to the park. A run row
  whose payload will not decode refuses the reject. Reject there refuses `--reset`,
  empty guidance and any findings selection, as well as an exhausted FIX
  number or guidance containing reserved plan syntax, before anything
  changes.
  These stops land here only from `implementing` or `active` (the park's
  `await_review` sources); from anywhere else they keep `merge_test_failed`.
- **The merge gate's time-bound kills** — the project's own
  `test_timeout` stopped the gate's full suite before the rebase, or the
  post-rebase build or tests after it (`Merge gate exceeded its time
  bound; no failing test was detected`). Its
  reason is a whole Diagnostic, recorded on the run row and the park's
  blocked event: the leg and the bound that stopped it, how long it ran,
  and four steps -- the approve step, compare with how long this gate
  normally takes, trim the suite, and the raise command for
  `test_timeout`. The gate writes its `merge_gate_result` row -- `TIMEOUT`
  for the suite, `FAILED` `rebase_blocked` with any failed fast check
  beside it for a post-rebase kill -- and nothing else: no blocked of
  its own, no base comparison, adjudication, FIX generation, automatic rerun or allowance claim. It
  parks with `stop_origin = merge_gate`, so approve and reject mean what
  they mean for the three stops above: approve re-runs the merge gate on
  the unchanged head, and reject appends one FIX from the operator's
  guidance. That FIX is the operator's, so the allowance stays as it
  was. Only hashd's own bound qualifies: with no positive `test_timeout`
  what expired is an enclosing deadline, and the gate keeps its blocked
  exit back to `active`; a suite that exits non-zero on its runner's own
  timeout is an ordinary failure. The rebase leg's other blocked exits
  -- its fetch, a command that cannot be parsed or is not configured,
  the auto-resolve and regeneration builds, the migration renumber --
  are not kills of this bound and keep that exit too. The kills land
  here only from the park's `await_review` sources; elsewhere they keep the
  blocked exit.
- **The test stage's time-bound kills** — the project's own
  `test_timeout` stopped the per-commit test stage's build or test
  command (`Test stage exceeded its time bound; no failing test was
  detected`). Its reason is the same whole Diagnostic, recorded on the
  run row and the park's blocked event, and its stage note is recorded
  `blocked`. It parks with no stop origin, so approve re-runs the same
  micro-commit and reject re-runs it with the operator's guidance, as
  for the implementer stops; nothing is adjudicated, guarded or probed,
  and no new cycle entry exists for it. Only hashd's own bound
  qualifies: a runner's internal timeout is an ordinary test failure,
  and a staging or pre-commit hook kill and a stage with no positive `test_timeout` keep the failed run.

  **Check-result stops keep their landings.** A rebase conflict goes to
  `merge_conflicts`; a test failure after rebase, a test-kind ruling, an
  inconclusive base comparison, no decision, a refused admission, an
  ineligible state, a story with no requirement and an allowance another
  execution consumed go to `merge_test_failed`; a found secret, a
  timeout no positive `test_timeout` bounded, a refused rebase or a
  dirty worktree go back to `active`, where
  `hashd run` is offered. Those are the checks reporting on the branch,
  not an agent giving up, and each already lands where its cure is
  offered; at the agent-stop park Go would only mean "re-run the
  gate", which those landings already offer. At a secret-scan block the
  operator can also accept a reviewed finding -- the `gitleaks_allow` row -- which writes the `.gitleaksignore` entry on the story branch. For a
  finding the row lists in `repository_choices` (its scan read
  `.gitleaks.toml` or the built-in rules and recorded the value), the
  accept can instead cover the value in the whole repository
  (`--whole-repository`): an allowlist entry for exactly that value in the
  branch's `.gitleaks.toml`, created with the built-in rules kept
  (`[extend] useDefault = true`) when missing. The run
  verb (Go) then re-runs the gate, whose next scan establishes the
  verdict.

Stage deadlines and exhausted infrastructure interruptions are failures, not
approval requests. In all three adjudication legs and partial breakdown they
end the run `failed`, preserving work and the available diagnostic for explicit
retry. Failure handling neither creates clarifications nor authorizes a commit
or plan rewrite.
 Older executions replay
their recorded routing; an already-created clarification keeps its answer path.

An unusable-output stop reaches the human gate only after both a session-resume
attempt and its fresh fallback have been spent in this run. A first full-prompt
attempt still fails for explicit retry. The classifier must recognize no known
fault, the invocation must have an ordinary exit without an invocation error,
and stdout/stderr must contain actual agent output. Deadlines, spawn/stream
errors, interrupts and recognized network/provider failures remain failures.
Transcript-wide token matching can conservatively classify a quoted error as
a fault and miss this park; see [classification details and limitations](docs/AGENT_MANAGEMENT.md#agent-stop-classification).

The FSM's `no_active_work` verbs do survive all of those exits — each
clears `runner_stage` — but the two things the stop calls for do not: the
gate verbs that answer it, and a durable record of why it stopped beyond
the agent's own free text in a log.

The landing sends that stop through the human gate the run workflow
already parks on. Same park, same signal, same two routed verbs (approve
and reject — see the replan note below) — and deliberately **not** the
same decision, and **not** the same approve:

- **No confidence decision.** `DecideHumanGate` grades the latest
  `stage_review` row, and that lookup is workstream-scoped with no
  micro-commit filter. At a stop on micro-commit N the row it reads is
  N−1's, so an approving above-threshold review of work that already
  landed would auto-continue and commit the half-finished tree. The
  landing parks in **every autonomy mode** instead.
- **Approve means "have another go at the same micro-commit."** The
  review gate's approve re-enters with `ApprovedCurrentDiff`, which skips
  implement/review and commits the current tree. Here it re-enters with
  nothing carried forward, so the next cycle selects the same still-undone
  micro-commit and re-runs implement against it. Nothing is committed
  until an implement actually succeeds — the frozen-work rule.
- **The stamp is cleared.** Not by the park — the park only transitions,
  emits and patches the run row. The deregister is the cycle's own exit
  (`finishPreserving` with `preserveStage=false` → `DeregisterRunner`),
  the same thing the exit this landing replaced did. It stays
  load-bearing: `runner_stage` is what the FSM's `no_active_work`
  guard reads, so preserving it here would withhold `skip` /
  `edit_commit` / `add_commit` (self-transitions at
  `awaiting_human_review`) at the very stop that needs them.

A block that DOES carry clarification ids keeps its own exit
(`finishBlockedCLQ`): it is already answerable, its marker drives the
answer-resume dispatch, and its `runner_stage` stamp is preserved for
that.

Other agent-produced stop shapes are deferred call sites, one line each.
This section does not list them — the runner cycle has many exits that
finish `StatusBlocked` at `implementing`, and a short list would be read
as complete. Find them by shape: an exit whose reason is an agent's or a
judge's own text rather than an answerable clarification
(`finishBlockedCLQ` marks the ones already answerable, which are not
candidates). The carve-out is by **cause**, not exit status: a stop from
outside the work — usage limit, expired login, provider overload, worker
death — is never a candidate, because its cure is a re-run, not a
review.

One is named anyway, because the shape rule above will not find it and
it is the give-up an operator meets most: the **exit-0 attempt that
modified nothing** (`<agent> made no changes`). It is not an agent
error at all — the agent returned a clean result and `git status` came
back empty — so it never reaches the classification arm, never sets
`StopAtHumanGate`, and ends the run `failed` at `implementing` with a
`FailureHelp` naming `hashd reject`, which `available_actions` does not
offer there. This is a current mismatch between recorded advice and admitted actions.
Before it ends the run, such a turn takes the cycle's one automatic
continuation, the questionless stop's (above): the stage reports the outcome as
`MadeNoChanges`, never by its title, and the workflow resumes the same session
once with `include_implement_no_change_continuation.md`: the turn ended before
the change was made, finish the task, and do not end the turn while a command
it started is still running. The stage boundary between the two turns is
unchanged: its settle waits for commands the first turn left running and ends
none, and if they outlast the stage's deadline that failure stands and nothing
continues. The second turn runs under the stage's own deadline. Unchanged
again, the run fails as above. Nothing about the agent's name or words decides
it, and the paths that send an unchanged tree on to verification (ruled
repairs, commit repairs, CARRY) never reach it.

The park writes the record in the one write that blocks the run row, and
it has three parts, plus a fourth on the concern-triage stop:

- The **cause** — a single bounded line, the stop's kind followed by one
  line of the agent's own text. WHICH line is the exit's to say, and it
  travels beside the body as `runflow.StopBodyKind`: the **first** line
  when the exit composed the body (`<agent> blocked: ...`, a deadline's
  fact block), because a composed cause leads with its point; the
  **last** non-empty line when the exit handed over captured output,
  because that is where a stop states its conclusion. This is
  `gate_reason`, and it is the part every read shows. When the stopped
  micro-commit's latest test stage found that a configured gate
  command's script or executable no longer exists, that cause (naming
  the config key) takes the kind's place, and the record's next steps
  lead with the command that repoints the key, ahead of approve and
  reject. No re-run reaches that cause; the fix is the config value.
  A program not installed on the runner is reported by name with the
  machine and runner, and installing it there leads the next steps,
  ahead of the repoint command. This includes each program the
  command's own output reports as not found (a shell's, env's, make's
  or the OS exec's report) that the run's PATH does not hold.
- The agent's **full text** — durable on the run row and in the cycle's
  stage note, folded the way a stage failure folds (kind, then the
  agent's words, then the next steps under `Suggestions:`). The exhausted ladder records `failed` — the stage did fail — so its diagnosis and its `hashd log` pointer still render
  there. The bare block records `blocked`, because nothing broke, and
  its text is the part still waiting on a renderer: that is
  **STORY-0004**, and this landing keeps the durable record and the
  existing cap meanwhile, which is why the one line that always renders
  (the cause above) composes the agent's words in rather than stating
  the kind alone.
- The **stop origin** (`stop_origin = concern_triage` or `merge_gate`), on
  those stops only — which check the decision answers. For concern triage
  an orphaned approve or reject dispatches its run with that check waived
  for the micro-commit the run row names; a merge-gate stop's orphaned
  approve is a plain run, and its reject (live or orphaned) appends a
  FIX first. It is written, carried
  over and retired with the park kind below; the park kind stays
  `agent_stop`, so every reader of the kind treats this park as any
  other agent stop.
- The **park kind** (`park_kind = agent_stop`) — the machine half, and
  load-bearing rather than informational:

> If the run workflow closes while the workstream is still parked
> (cancellation, an unrecognized action, a janitor sweep), a later
> `hashd approve` has no workflow to signal and falls to orphan
> recovery — which dispatches `ApprovePostReviewExhaustion`, i.e.
> **commit whatever is in the worktree**. At a stop park that would
> commit the half-finished tree the landing exists to protect, and
> `available_actions` offers approve at `awaiting_human_review` either
> way, so the operator cannot tell the two meanings apart. The recovery
> therefore reads `park_kind` and dispatches a plain run for an
> agent-stop park: same micro-commit, re-implemented, nothing committed.
>
> Only a workstream with **no runs at all** keeps the commit meaning by
> default — it cannot have stop-parked. An *indeterminate* read (the
> query failed, the payload will not decode) resolves the other way, on
> the rule the liveness probe already follows: a probe failure is not a
> verdict. A spurious re-implement costs a cycle; a spurious commit
> lands the frozen tree.

Because the recovery branches on it, `park_kind` has to be on the row
whenever the workstream is parked — so the write order at both ends puts
it there first and takes it away last. The park writes the run row
**before** the FSM transition that makes approve eligible, so a park that
half-completes (an emit fails, the activity expires — these run
`MaximumAttempts:1`, so nothing retries) can leave a workstream parked
but never one parked without its kind. The resume mirrors it: the reopen
clears the title, explanation and gate_reason but **carries the kind
over**, because it commits before the transition back to active that it
pairs with, and in that window the workstream is still parked. The kind
is retired by the row's next outcome — a fresh park rewrites the record,
a run result replaces the payload.

The operator actions at an agent-stop gate have the following contract.
An orphaned gate has the same database state but no open run execution;
an unavailable sidecar cannot establish that an execution is orphaned.

| Action | Live workflow | Confirmed orphaned workflow |
|---|---|---|
| Approve | Signal the parked run to implement the next undone commit; do not approve the stopped diff for commit | Dispatch implementation with the stop-kind semantics; restore the gate and blocked run only if dispatch was definitely refused |
| Reject with feedback | Signal feedback to implementation and persist it for the same commit's reviewer | Forward feedback in the new run input and persist it for that commit's reviewer; restore the gate and blocked run only on a definite dispatch refusal |
| Reject with explicit reset | Discard staged, unstaged and untracked changes back to HEAD before resuming; retain committed work | Validate and perform the same reset before recording the decision or changing state; refuse an unavailable worktree or in-progress merge/rebase before mutation |
| Approve / reject at a merge-gate stop | Approve signals the parked run to re-run the merge gate unchanged. Reject appends one FIX carrying the feedback, even after add-commit, then signals; refuse findings selection (`--findings-file`, `--include-forge`, `--no-local-findings`, `--no-forge-findings`, `--exclude-finding`), `--reset` and empty feedback before mutation; write no guidance row, the FIX carries it | Approve dispatches a plain run that re-runs the gate. Reject appends the same one FIX, then dispatches a plain run; the same refusals; no guidance row |
| Skip / edit-commit / add-commit | Preserve the gate and worktree; the subsequent decision selects the next undone commit from the amended plan | Same plan semantics; the subsequent decision dispatches a new workflow |
| Reset | Confirm closure, re-validate, reset to baseline and retain the reset plan; await explicit run | Confirm absence, then the same reset |
| Replan | Confirm closure, re-validate, reset to baseline and story skeleton; await explicit run | Confirm absence, then the same preparation |
| Close / reopen | Confirm closure before committing close or removing artifacts; a later reopen must have no old singleton owner | Confirm absence before close; preserve the branch when reopen is intended |
| Run / retry | Refuse at a review park: approve or reject is the continuation; at an agent stop Go is the continuation, through the release | Refuse at a review park: approve or reject performs recovery with the correct gate meaning; at an agent stop Go performs that recovery |

Outside a merge-gate stop, rejection at an agent stop targets the **next undone plan commit**, including
after skip. The latest review can belong to a previous commit in the same
run and must not determine this target. Reviewer guidance is scoped to the
selected commit while the implementer receives identical feedback through
the signal or dispatch input. Review-gate rejection uses the same selection,
including after skip.
Deduplication only counts guidance visible to the receiving run: an orphan
continuation gets a fresh row when an earlier run consumed the same ruling.
Nothing recommends a new run while the human gate remains open, including stops with a failed stage.
A requested Git reset that fails after starting reports failure and possible
partial reset; continuation is not dispatched as though it succeeded.

A delivered decision freezes structural edits until the runner claims its
continuation. The `approving`/`rejecting` transitional marker has no
display expiry in this interval; a queued signal does not expire with the UI.
The one exception is a merge-gate stop's reject: its FIX, its
`microcommit_added` and `plan_changed` records and an expiring `rejecting`
marker land in one transaction before delivery, so after a crash before the
signal or dispatch, a reject retried with the same guidance re-delivers that
FIX (a duplicate signal is drained at the next park), and a workstream left
`active` with the FIX takes `hashd run` once the marker expires. The FIX's
records for the parked run identify it as the pending reject's after
housekeeping clears the expired marker. The retry writes whichever of the two
records the FIX lacks.
The runner's continuation claim atomically sets `runner_run_id`, clears
`runner_claim_token` and `runner_stage` and clears the marker in one
statement, landing only where [the busy guard](#the-busy-guard-structural-verb-lock)'s
claim rule admits it; the live claim is the busy evidence until the first
substage write, and the claim emits no event.
A stage event clears only ordinary display progress, using a conditional SQL
update that excludes `approving` and `rejecting`. A stale event read therefore
cannot erase a newer decision or emit a false clear notification.

Both gates schedule their resume activity with cancellation acknowledgement
required and the shared heartbeat ticker enabled. On a recovery cancellation,
the workflow waits for that activity to return before reporting closure; this
includes a rejected-work Git reset that is still stopping. The heartbeat bound
uses the quick-activity deadline, and the recovery closure budget is
unchanged: if stopping takes longer, recovery refuses without touching the
plan or worktree and can be retried once the activity has stopped.
Reset and replan can cancel a pending handoff, and close remains available;
each must confirm closure before changing work. A lost start reply leaves the
continuation unconfirmed and preserves its handoff marker, rather than restoring
an old gate over a possibly accepted execution. Run/retry cannot overwrite it.
A lost signal reply likewise retains the decision until consumption or recovery.

Close checks the current owners of the run, merge, resolution and add-commit
workflow IDs after cancellation, refusing a replacement execution or an
unavailable probe. Amendment continuations share the project lifecycle lock;
a bounded activity refuses contention promptly, preserving the recorded
amendment for a subsequent operator decision.

Approve and reject are the only decisions this landing **signals**.
`replan` is the third verb offered at the park, and it does not ride the
gate signal at all — the signal carries only the approve/reject
`handleHumanGate` accepts. `POST /workstreams/{id}/replan` instead
**closes the parked execution** and then does its state work
synchronously: cancel `run:{project}:{ws}`, wait until Temporal reports
that exact run closed, re-validate the row, reset the worktree to the
baseline, write the story skeleton over the plan, and delete the
discarded plan's reviews. A partial replan (`from_commit` past the plan's
first micro-commit) instead rewinds to before its boundary, keeps the plan
with the boundary and every later commit unmarked, and deletes the
rewound commits' reviews and every whole-branch final verdict (those with no
micro-commit id); the kept commits' reviews survive. The parked run row is retired by the move back
to `active` rather than by the verb (see below) — that row is a
`blocked` record of a run nothing can resume now, and left standing it
would keep `hashd show` reading `active / blocked` with the discarded
plan's `gate_reason`. The plan itself is
**not** regenerated there; a full replan's regenerates when the operator runs the
`hashd run` the endpoint's reply asks for, which picks the replan
guidance up as `replan_feedback`. That two-command shape is the
contract, not a shortfall. A partial replan's tail regenerates on that same
run: its breakdown re-derives the boundary and every later entry behind the
kept prefix, with the replan feedback, before anything is implemented.

Two things end at a replan and they are not the same thing: the
workstream's **stage** moves to `active` (an FSM transition), and the
run **workflow** closes (an execution ending). Closing the execution is
what makes the second command possible — leave it open and its singleton
refuses the very `hashd run` the reply names, while a late approve or
reject resumes it onto a worktree the replan has already reset.

`reset` is the fourth verb at the park and takes that same pair of
steps, for the identical reason: it also lands on `active` and also
invites a `hashd run`, so it closes `run:{project}:{ws}` before it
touches the worktree and refuses on an unconfirmed close. Its refusals
raised after the close say so, the same way replan's do. Reset also
re-validates the target and singleton after closure, but keeps the plan
rather than regenerating it. `close` validates its FSM edge, confirms
closure of the run, merge, resolve and add-commit executions, and only
then commits the terminal state and removes the worktree. A failed
cancellation leaves the worktree and database state intact; cancellation
requests already accepted may still take effect.

**Parked-run retirement belongs to the transition.** A park records
`status='blocked'`, `blocked_reason='awaiting_human_approval'`, park kind
and `gate_reason`. `fsm.ClearBlockedRunOnExit` retires it on every exit from
`awaiting_human_review`, including reset, replan and close, and on reopening a
workstream closed while parked. New verbs inherit retirement through their
transition. Self-transitions (`skip`, `edit_commit`, `add_commit`) never call it
because the gate remains open.

Approve/reject safely reach it through either recovery path. Signal-based
recovery resumes the same run; `reopenRunAfterGateResume` has already
committed the row repair, leaving nothing blocked. Orphan recovery dispatches a
fresh run, so retirement ends the old row. Dispatch failure rolls back both row
and stage in either recovery path.

Retirement clears status and `blocked_reason`, but `gate_reason` remains
in the data JSON. It is therefore read with the workstream's stage, not from the stored row alone.

`POST /workstreams/{id}/open` moves the workstream `closed` /
`closed_no_changes` -> `active` through `fsm.TransitionWorkstream`
(`fsm.TransitionWorkstreamReopen`), which writes status, worktree and cleared
close metadata in one CAS and retires any parked run row in the same write.

The order is load-bearing and the failure path follows from it. The
close is the **first irreversible step**, not a preparation ahead of
them: it comes before the worktree and the plan are touched, but it is
itself an effect that no later refusal takes back. An unconfirmed close
is therefore a refusal, not a shrug — a cancel the sidecar rejects, or
one it accepts but nothing honours, fails with the run still open and
the worktree, plan, session, runner state, status and guidance
untouched, and says which of the two happened, because an accepted
cancel stays pending on that run. Retry the same `hashd replan`; a partial
replan re-runs `hashd replan <ws> --project <p> --from-commit <commit>` (its feedback
read from a file holding the exact text), as the refusal names, since a plain
`hashd replan` would discard the prefix it keeps.

A server with **no sidecar connection at all must refuse recovery**.
Unavailable Temporal is not confirmed workflow closure: executions
persist across API restarts, whether or not this API instance started a
worker. Reset, replan and close return a failure before changing the
worktree, plan, session, guidance, close metadata or parked run row.
An actual NotFound/closed response from Temporal permits recovery; a nil
client, failed describe, refused cancellation or unconfirmed cancellation
does not. This supersedes the earlier nil-client-success requirement.

A refusal after successful workflow close reports both the closed run and
what remains untouched. An operator decision can arrive during that round trip,
so revalidation requires unchanged status, plan and worktree, an available
`replan` trigger and no replacement execution. Drift returns 409 without
resetting. The named closed run explains why the park has no workflow;
approve/reject still use orphan recovery (`PARKED_RUN_CLOSED` below).

Revalidation does not read the branch's live fork point.
`resetWorktreeToBase` owns that read and shares it with `/reset`, so its
refusal cannot name a run; the caller adds the same closed-run note.

A failure after reset reports where the worktree now stands and points to an
idempotent retry: a full replan's is already at baseline; a partial replan's is
already rewound to just before its boundary, with the earlier micro-commits'
code kept, and its retry is `hashd replan <ws> --project <p> --from-commit <commit>`
(its feedback read from a file holding the exact text; the raw `POST` only for
an ops-root request, which the command cannot repeat). Guidance is the only append-only step; retries
skip text already pending rather than adding a duplicate for later breakdown.

Cycle exit `stop_human_gate`, park core `runflow.ParkStopForHumanReview`,
outer branch in `WorkstreamRunWorkflow`.

```mermaid
stateDiagram-v2
    [*] --> IMPLEMENTING : hashd run
    IMPLEMENTING --> CLQ : block WITH clarification ids
    CLQ --> [*] : ends blocked, answerable (stamp preserved)
    IMPLEMENTING --> PARKED : bare block / exhausted ladder, every autonomy mode (stamp cleared)
    PARKED --> IMPLEMENTING : approve (re-implement, commits nothing)
    PARKED --> IMPLEMENTING : reject (re-implement with the ruling)
    PARKED --> ACTIVE : replan (closes the run, resets to baseline; plan regenerates on the next hashd run)
    PARKED --> ACTIVE : partial replan (closes the run, rewinds to before from_commit; plan kept, tail unmarked)
    PARKED --> ACTIVE : reset (closes the run, resets to baseline; plan kept)
    PARKED --> PARKED_RUN_CLOSED : run workflow closes (cancel / unrecognized action)
    PARKED_RUN_CLOSED --> IMPLEMENTING : approve, no workflow to signal (park_kind decides)
```

`PARKED` and `PARKED_RUN_CLOSED` are the **same workstream stage** —
`awaiting_human_review`. Nothing here transitions to the `closed` stage:
what closes on that edge is the run workflow, not the workstream, which
is why the second node still offers approve. It is drawn as its own node
only because the approve arriving there has no workflow to signal and
goes through orphan recovery, where `park_kind` decides its meaning. The
run it dispatches keeps the parked run's `--once` and `--autonomy`, read
from the dispatch record beside `run_dispatch_id` (`run_dispatch_once`,
`run_dispatch_autonomy`), which every run dispatch writes; a reject there
dispatches the same way.

`ACTIVE` is the workstream stage too — the FSM's `active`. The replan
and reset edges close the run workflow on their way there, but the arrow
is the stage move; the execution ending is the step that makes it safe,
not the destination.

#### Scope Adjudication (operator-invoked, advisory)

The review loop has two moves — retry or park — and it deadlocks when the
reviewer's objection is something the implementer structurally cannot fix: a
plan-scoping dispute over *where* work belongs, which neither party has the
authority to settle. `hashd workstream adjudicate <ws> [--commit <mc>]
[--wait] [--wait-timeout <dur>]` runs a read-only scope judge over the stuck
review and reports.
It is **not** wired into the runner loop, not auto-invoked, and mutates no
workstream state; the operator runs it, reads the briefing, and decides.

```mermaid
flowchart LR
    OP[operator: hashd workstream adjudicate] --> API[POST /workstreams/id/adjudicate]
    API --> WF["adjudicate:{project}:{ws} workflow"]
    WF --> ACT[RunnerScopeAdjudicate activity]
    ACT --> CTX[assemble dispute record:\nplan block, latest review,\nimplementer summary, guidance, diff]
    CTX --> J[scope judge agent\nprompts/scope_adjudicate.md]
    J --> N[normalize: cite-to-rule,\nconfidence floor, briefing guarantee]
    N --> ROW[(reviews row\nreview_type=scope_adjudication)]
    ROW --> SHOW[hashd show / --wait briefing]
    ROW -. never read by .-> LOOP[review loop / triage / lineage]
    J -. call cannot run .-> FAIL[no ruling row:\nworkflow fails non-retryably\nwith the Diagnostic]
    FAIL --> REFUSAL[GET /adjudication refusal\nand --wait error]
    REFUSAL -. retry .-> OP
```

The judge rules on **where work belongs**, never on **what the software
should do**: if resolving the dispute requires changing or interpreting an
authored artifact (requirements, spec, an AC, a human-written prompt), it has
no jurisdiction and returns `CANT_TELL`. Rulings must cite to rule — a
`file:line`, AC id, plan block, or prior operator ruling — an `OUT_OF_SCOPE`
ruling must additionally name a target micro-commit that exists in the plan,
and every ruling must clear the active autonomy mode's commit-confidence
threshold; the normalize layer downgrades anything else (missing citation,
missing or phantom target commit, sub-threshold confidence) to `CANT_TELL`.
Every outcome, `CANT_TELL` included,
carries a six-section briefing (dispute, reviewer position, implementer
position, artifacts marked authored/derived, the single question the dispute
hinges on, and concrete operator options).

The ruling persists as a `reviews` row with
`review_type = 'scope_adjudication'`. The review-list queries
(`ListReviewsByMicrocommit`, `ListReviewsByWorkstream`,
`ListLatestReviewsByProject`) exclude that type, so the ruling never enters
review history, the review prompt, oscillation triage, runtime status, or
lineage surfaces — advisory means the loop cannot see it. `hashd show <ws>`
surfaces the latest ruling's verdict and hinge question.

A judge call that cannot run (a run error, no result, or a classification
other than success, after the runner's attempt ladder) writes **no** ruling
row: no judge ruled, so the latest ruling stays the earlier one. The activity
ends with a non-retryable error carrying a Diagnostic titled `The scope judge
could not run: <reason>`, the way a launch refused on configuration ends it.
While that failed run is the latest execution of `adjudicate:{project}:{ws}`,
`GET /workstreams/{id}/adjudication` reports the Diagnostic in its `refusal`
field beside the earlier ruling, and `--wait` returns it as the command's
error with a non-zero exit. A running or later completed judge supersedes it.
The judge runs outside any run, so there is no resume: the retry is to invoke
`hashd workstream adjudicate <ws> --commit <mc>` again.

Advisory is precise, not absolute silence: the judge runs through
`agents.RunStageWithOptions` like every agent stage, so the standard
agent-stage envelope still rides — active-invocation registration (an
in-flight judge honestly shows as agent activity), agent-stage event rows,
agent_calls, and transcripts. What never happens is an FSM transition, a
workstream-row write, or any consumption of the ruling by the runner loop.

**Partial breakdown (Tier 2):** the "architect" *is* the `breakdown` engine
re-invoked in **partial** scope — `RunPartialBreakdownStage`
(`server/internal/runflow/partialbreakdown.go`), the breakdown
generator run in partial scope with the conflict context: the failing
test, the judge's verdict + reason, and the existing plan with committed commits
**frozen** (the plan also carries the acceptance criteria, the fixed
requirement). It re-derives **only the uncommitted tail**:

- **Committed (`Done: [x]`) micro-commits are frozen** and preserved verbatim.
  The agent regenerates only the uncommitted tail; `ReplaceUncommittedTail`
  (`server/internal/plan`, the Go-canonical plan mutation) splices the new tail
  onto the committed prefix and **fails closed** (→ human) if a committed commit
  would land in the regenerated region.
- **The worktree is NOT reset.** The implementer's in-flight work stays; it gets
  the re-derived task on the next attempt and refines its work against it.
- After re-derivation the engine **re-selects** the in-flight micro-commit from
  the new tail (the previous selection may have changed).

| Mode | After re-deriving the tail |
|---|---|
| Gatekeeper / Autonomous | apply and re-implement against the revised tail |
| Supervised | apply, then block for plan review (`hashd show` / `hashd run` to continue) |
| can't resolve | raise a blocking clarification — a human decides |

**Safety boundary:** the partial breakdown rewrites micro-commit **tasks** only —
**never** the story's acceptance criteria/requirement ("task ≤ requirement"), and
**never** committed work. It is autonomous-eligible precisely *because* it is
breakdown, which structurally produces tasks from a fixed requirement and cannot
reach it. The budget is one partial breakdown per failing-test signature: if the
re-derived tail still oscillates, Tier 3 (human) takes it. This is the same
`breakdown` generation engine as the initial plan — differing only in scope
(uncommitted tail vs whole plan) and in leaving the worktree intact.

The validation hooks into the runner-stage write (`RecordRunnerSubstage` in `server/internal/runflow/substage.go`): when both the previous and the new `runner_stage` are in the spec's state set, the transition must match a registered edge. Cross-domain transitions (`preflight → breakdown`, `review → human_review`, anything involving `merge_gate` / `final_review`) are accepted unconditionally — those values are outside the implementing sub-FSM's state set.

Stages without sub-FSM (light operator-decision stages):
- `active`, `awaiting_human_review`, `ready_to_merge`, `final_review_with_concerns`, `merge_test_failed`, `pr_open`, `pr_approved`
- Terminal: `merged`, `closed`, `closed_no_changes`

`drafting`, `draft`, `editing`, and `approved` are story-lifecycle stages, not workstream stages, so they are intentionally outside the workstream model here.

Sub-FSM transitions are **code-driven**, not operator-driven. Macro FSM transitions are operator-driven (or auto-fire on macro-stage completion). Both layers have validated transitions.

#### Timeouts

The bounds below are the substage slice of the whole set; **Deadline inventory** under the Execution Model enumerates every bound that stops work while it runs or holds a failure back before it is reported, with the setting that moves each one.

Substage timeouts have one effective settings source. Stages with an in-process primary timeout use `stages.<name>.timeout`, resolved by `defaults.yaml < system config < project config`; housekeeping derives their failsafe threshold as the effective `stages.<name>.timeout` plus `stagetimeout.OrphanReapMarginSeconds` (one housekeeping sweep interval). Runner-only substages live in `runner_stages.<name>.timeout`, resolved by the same `defaults.yaml < system config < project config` layers. Each runner-only entry is one of:

- A duration string: `"300s"`, `"10m"`, `"1h"` — see `server/internal/duration`.
- `"NA"` — no timeout (idle / operator-paced / pure-logic substages); housekeeping skips entirely.
- `"config"` — uses the effective project `test_timeout`, resolved at sweep time.

**Runner-substage failsafe settings:**

| runner_stage | timeout | rationale |
|---|---|---|
| `preflight` | NA | pure logic, sub-second |
| `breakdown` | `stages.breakdown.timeout + 300s` | derived failsafe; stage default is 900s |
| `select` | NA | pure logic |
| `clarification_check` | NA | pure logic |
| `concern_triage` | `stages.concern_triage.timeout + 300s` | derived failsafe; default value is 120s |
| `implement` | `stages.implement.timeout + 300s` | derived failsafe; default value is 1200s |
| `test` | config + 300s | `test_timeout` plus failsafe margin |
| `lint` | the `test` row | the lint stage's stamp has no row of its own and is reaped at the `test` threshold, margin included |
| `adjudicate` | config | `test_timeout`, no failsafe margin |
| `adjudicate_test`, `adjudicate_build`, `adjudicate_review` | the `adjudicate` row | each judge's stamp has no row of its own and is reaped at the `adjudicate` threshold |
| `rerun_test`, `rerun_build` | the `test` row | a judge-requested re-run's stamp has no row of its own and is reaped at the `test` threshold, margin included |
| `review` | `max(stages.review.timeout, ReviewFloorSeconds) + 300s` | stage default 900s; the 3600s review floor makes the default failsafe 3900s |
| `human_review` | NA | indefinite by design |
| `qa_gate` | NA | pure logic |
| `commit` | `runner_stages.commit.timeout` (default 120s) | one budget for staging, commit hooks, bookkeeping and optional publication |
| `merge_gate` | config + 300s | `test_timeout` plus failsafe margin |
| `merge_gate_rerun` | the `merge_gate` row | a judge-requested re-run of a merge-gate verification has no row of its own and is reaped at the `merge_gate` threshold, margin included |
| `merge_gate_lint` | the `merge_gate` row | the merge gate's lint check has no row of its own and is reaped at the `merge_gate` threshold, margin included |
| `final_review` | `max(stages.final_review.timeout, ReviewFloorSeconds) + 300s` | stage default 1200s; the 3600s review floor makes the default failsafe 3900s |
| `qa_verification` | the `final_review` row | the QA evidence step runs the final reviewer under final review's settings and has no row of its own |

**Commit supervision.** Each new cycle snapshots
`runner_stages.commit.timeout` once. A positive duration bounds staging,
inspection, `git commit` and the rest of the commit stage; local commands
inherit it instead of a separate ten-second cutoff. The single-attempt activity
heartbeats, waits for cancellation acknowledgment and allows
`stagetimeout.RuntimeBufferSeconds` for cleanup/reporting. Remote fetch/push
also retain `git.network_timeout` within the remaining stage budget.
`config` resolves to `test_timeout`.

Commit is the table's only stage that refuses `NA`; elsewhere it means no
bound and housekeeping skips the substage. Commit has no unbounded fallback:
without an in-process budget it still stops at the fixed 180s activity limit,
reported against the cycle's options rather than a setting the operator can
raise. `ResolveCommitStageTimeout` rejects `NA`, empty and non-positive
values with a Diagnostic naming the key.

Git commands run in their own process group. Cancellation sends SIGTERM; the five-second pipe/shutdown allowance bounds waiting, and remaining group members receive SIGKILL on exit. This preserves hooks and user files; no lock is removed. Captured commit-failure output is retained as captured in the existing story/run transcript before cancellation is propagated. These are ordinary cancellation and process-group cleanup guarantees, not proof of complete cleanup after server death or of ownership of deliberately detached children. Interrupted attribution recovery remains a separate contract.

**Activity timeouts.** Each runner agent substage is a Temporal activity. Its
effective timeout maps to `StartToCloseTimeout` with a 60s margin; gate stages
such as `final_review` use a fixed floor. Long stages also use a 120s
`HeartbeatTimeout`, fed every 30s by `startActivityHeartbeat`. Temporal
detects a killed worker within that heartbeat window, without waiting for
StartToClose or housekeeping.

The `agentActivityOptions` `RetryPolicy` separates crash-safe retries from
one-shot work:

- Tier A uses `MaximumAttempts>1`: implement, adjudicate, concern_triage, test,
  probe, detect, provision, final_review and review, plus the Arc decision
  apply, record and release legs (`idempotentActivityOptions`), whose repeats
  converge on the one write. Review stores cumulative
  latest-wins records; its outcome errors carry the non-retryable
  `review_outcome` marker.
- `MaximumAttempts:1` retains heartbeats but prevents whole-body replay of
  merge checkpoints (merge_gate, final_review_concerns), single-activity
  mutations (add_commit, plan_split) and commit.
- The merge gate and its regeneration heals, the resolve attempt and
  recovery, the human commit, the recovery-answer
  schedule, the planning/edit result finalize and the archive send an
  `entered` heartbeat before any work and return its error if it fails (the
  resolve legs send their current leg, which their beats carry). A heartbeat timeout
  carrying no heartbeat detail is a missed delivery: the body never started.
  `awaitDelivered` (or `awaitDeliveredWith`, for resolve's forced-cancel
  wait) records `delivery_missed` and `stage_retried`, then re-dispatches the
  same input once; an entered attempt, a second miss and every other failure
  end.
  RunProjectDescribe and the forge sign-in steps are not delivered legs
  (a sign-in's lost dispatch ends as a visible failure its person retries).
- The plan writers, breakdown and partial_breakdown, keep one Temporal
  attempt and get one workflow-level retry, on heartbeat-reported worker loss
  only. The `stage_interrupted` and `stage_retried` timeline rows land first,
  then the run re-dispatches the same input in recovery mode. Each breakdown
  invocation gets its own retry. A second loss, and every other error, fails
  the run. The retry cannot bypass the plan-review gate. For
  breakdown, the plan, the answered guidance and the park land in one
  transaction, and recovery adopts a park this run made rather than re-running
  a populated plan's skip. Partial breakdown commits its splice before its
  park, so recovery adopts the pause when the workstream is parked and
  otherwise repeats the guarded splice, which keeps the committed prefix and
  touches only the tail. A clarification either leg opens lands with a
  `clarification_changed` row naming its run in the same transaction, so
  recovery returns a still-pending question this run asked as the block it
  was, instead of calling the agent again and filing a second one.

Agent outcomes normally return data with a nil error and never trigger activity
retries; only non-nil infrastructure errors do. Review's marked outcome errors
are the explicit exception to the nil-error convention, not to the no-retry rule.

**One timeout, one event.** The run's own activities catch a stage's timeout
first and write one `stage_timeout`; the activity's StartToClose bound covers an
activity that was killed. Housekeeping is the failsafe for what neither catches:
an orphaned stamp whose run workflow has closed (`temporalRunnerAlive` fails
alive), and the coarse merging and provisioning labels, which run inside one
activity. It writes the same event unless one exists since the stage was
entered, marks the latest run failed and records that failure, for a
runner-owned stamp in one transaction under the run-closing predicate (see
**Run close**). The entry time is the newest `stage_changed` event for the
current `runner_stage`; no column holds it.

A timed-out workstream reads `failed` through `last_run.status`. Neither it nor
its story changes stage, and nothing is rewound, freed or closed: a person
retries, resets or closes. The sweep's one automatic recovery is an unfinished
post-merge archive, re-run or escalated once per recorded failure ([Unfinished
archive](#unfinished-archive), **Janitor rule**).

**Engine-state janitor.** Every 5 minutes, per-project housekeeping reconciles
the re-derivable `temporal.db` against the FSM through `sweepZombieWorkflows`
(`server/internal/api/dispatch_engine.go`). It covers these workflow families:

- Workstream: `run`/`merge`/`resolve`/`addcommit`.
- Story: `plan`/`edit`/`plansplit`/`arcproposal`.
- Project-transient: `docs`/`discovery`/`detect`/`pmdescribe`.
- `pm:`/`mergelock:` are excluded; cancelling their parents covers them.

The OPEN pass cancels running executions whose entities are terminal or absent.
The CLOSED pass deletes their closed histories; the 7-day namespace retention
covers other histories, including failed runs an operator may inspect. Before
it deletes a `run:{project}:{ws}` history of a workstream that still exists, the
CLOSED pass runs the external-closure reconciliation (see **Run close**) over
every candidate run of that workstream, once per workstream per pass
(`runClosuresSettled`). Recorded, already closed, not external (the latest link
`Running`, `Completed`, `Failed` or `Canceled`) and not found are conclusive,
and the delete proceeds. A lookup error, the sweep's bound running out or a
failed outcome write is inconclusive: every `run:` delete for that workstream
is skipped and logged for this pass, and the next pass retries, with the
namespace retention the outer bound. A run the OPEN pass terminated gets the
ordinary `run_closed_externally` outcome, its reason the engine's terminate
event's (`engine janitor: pending cancel was never honored`), never the
`engine_cleanup` row's, recorded quietly when the workstream is `merged`,
`closed` or `closed_no_changes`. Absent workstreams, and workstreams whose
story is `closed_by_person` or `abandoned`, have no candidates: their `run:`
deletes proceed with no outcome recorded, a run the OPEN pass terminated
included. Other families are not evaluated; their deletes are unchanged. For
stories, OPEN covers only `implemented`/`abandoned`; CLOSED also covers
`draft_failed`. A live `edit:`/`plan:` on a failed draft may be resubmitted
recovery waiting for the PM slot. Closed edit history can be pruned because its
feedback was saved as `dropped_edits` before the status changed.

Project-transient workflows have no entity row: they are cancelled only after
72 hours and receive no CLOSED pass. `docs`/`discovery` IDs match exactly, so
`proj` cannot match `proj-staging`. Lookup errors other than
`sql.ErrNoRows` treat the entity as live.

Cancellation is a request. Human-gate and artifact-lock signal waits select
over cancellation so parked workflows exit CANCELED instead of waiting forever
in `Receive`. If a later sweep finds RUNNING with cancellation already pending
(`DescribeWorkflowExecution` extended info), OPEN escalates to termination.
Each action writes a durable `engine_cleanup` event with workflow ID, run ID,
action and qualifying reason, such as “workstream X is merged” or “story Y no
longer exists.”

Cancel/abandon/remove record operator intent; terminal status authorizes cleanup.
Removal also cancels the workstream's open executions inline, closes an attached
PR and deletes its remote branch (idempotent if already absent). The janitor
catches missed cleanup.

After 12 consecutive sweeps against one target (~1 hour), housekeeping emits one
project-scoped `engine_loop_detected` event with target, action, streak count
and first occurrence. It emits again only when the streak doubles. Skipping the
target or restarting the server resets the in-memory streak.

**Engine-health incidents.** `server/internal/enginehealth` debounces reports
from the `workflowOpen` liveness funnel, janitor visibility lists and a
Temporal SDK logger adapter installed at the in-server client dial. The first
two report success/failure directly; the adapter reports worker infrastructure
logs such as task-processing and poll failures.

Two failures within two minutes open an incident and emit one system-scoped
`engine_degraded` event carrying the incident's Diagnostic (source
`engine.health`). Its title follows the incident's first recorded failure: a timeout reads
"Temporal is answering slowly; status reads are late", anything else (a refused
connection, a worker poll failure) reads "Temporal is not answering; status
reads are failing". The explanation gives the failure count and the span from
onset to the last failure, and the time limit the first call ran under when it
timed out; only an incident whose every failure timed out adds that running
work is unaffected. The first error is its cause and per-source failure counts
are its facts. The first success at least one minute after the last failure
closes the incident with `engine_recovered`, including outage duration,
per-source failure counts and a summary sentence: "Temporal answering again
after Ns; N probes had timed out" (or "had failed", noting how many of them
timed out). These projectless events are durable in the ops-root events store
and broadcast over SSE to all subscribers, regardless of project filter.

Separately, SIGTERM-to-SIGKILL escalation for an agent subprocess emits a
project-scoped `agent_killed` event through
`/agent-invocations/killed`. It records workstream, stage, PID and whether
cancellation or timeout caused the kill.

### Operator Verbs

The generated entity edges and their guards determine admission. Client
controls consume the same availability; naming a command here is not permission
to bypass its guard. Admission and its state change are serialized before a
worker is dispatched. The worker continues the admitted operation; it must not
request admission again and reject itself as competing work. Failed dispatch
undoes only its own admission. Recovery and finalization use guarded edges too.

A command that changes an entity's state performs an edge, whether or not it
calls `fsm.Transition*`: one that writes status directly re-evaluates that
edge's guards first, under the project lifecycle lock, so admission is decided
in one place. The lock covers the re-read and the claim only; Git, model and
forge work happen outside it.

A guard protecting work in flight belongs on every edge that would disturb that
work, not only on the edge that starts it. `no_active_work` therefore sits on
every operator edge that would disturb running work -- the edges that leave a
publication-open state as well as `create_pr`, merge admission and the exits
that would disturb an existing merge, and the structural verbs -- once per
edge. A newly admitted PR merge enters `merging` before dispatch; its
input preserves the prior PR route, not a second permission to start work.

Work that is dispatched but not yet a state change holds a short-lived claim
(`transitional_status`). Only its holder clears it: a dispatch that loses a race
cleans up its own claim and never another's. Expiry reaps a crashed one.

While a `dispatching` claim is unsettled (`fsm.DispatchUnsettled`), competing
operator actions are withheld in `available_actions` and refused at admission:
no open workflow yet does not prove that nothing owns the workstream. Parked
Approve/Reject at `awaiting_human_review` keep their continuation path
while the old progress marker clears. Workstream detail, snapshot, list and
dashboard reads succeed during this normal interval and serve the transitional
status as `starting`; real activity-probe failures still fail the read, and the
restart safety scan retains its unsettled-dispatch refusal.

Recovery triggers (`reset`, `replan`) also refuse an unsettled dispatch. Once it
settles, they answer to the busy guard alone, so a workstream whose publication
or merge is wedged still has a route out.

| Operation | Current effect and boundary |
|---|---|
| Approve / reject | Decide at the human gate. At an agent stop Go (`hashd run`) takes approve's place: it releases the park to retry the stopped work and commits nothing; approve is offered only at the review park (the `review_park` and `agent_stop_park` guards, off the run row's park kind, where a kind that cannot be read takes Go). Review rejection carries selected findings and authoritative human guidance. `hashd approve -f/--feedback` carries the approval's own guidance: it is appended to the workstream's standing directives before the gates that resume per-commit work continue, it is the reason each `approve` ruling records at a final review with findings open, and an approval with nothing to attach it to (a story's own approval, a final review with no finding open) is refused with nothing recorded. |
| Go / reject at a merge-gate stop | Go (`hashd run`) re-runs the merge gate; approve is not offered there. Reject always appends one FIX carrying the operator's feedback; findings selection (`--findings-file`, `--include-forge`, `--no-local-findings`, `--no-forge-findings`, `--exclude-finding`) and `--reset` are refused, and no guidance row is written. |
| Reset / replan | Structural operations: respect busy guards, confirm closure of a parked execution, re-validate, then reset to baseline. Reset retains the plan; replan regenerates on the next explicit run. A partial replan (`from_commit`) rewinds to before its boundary instead, keeps the earlier commits and the plan with the tail unmarked, and the next explicit run regenerates the boundary and every later entry. |
| Run / retry | Resume eligible work under its current state and evidence. A review park requires approve/reject rather than a new run; at an agent stop Go releases the park instead of starting a run, carrying no guidance (reject carries it); retry does not bypass a pending decision. |
| Answer | Record the human ruling and follow the entity's clarification continuation. Answer persistence and dispatch ordering are specified under [Questions and Answers](#questions-and-answers). |
| Rebase | The rebasing stage: rebase the story's branch onto the base it recorded on a working branch, on its runner, and land it pushed with lease first when origin has it. Offered only while no step runs; at its conflict, AI resolve, Go (from a fix by hand) or cancel; see **Rebase** below. |
| Close / reopen / remove | Close confirms execution closure before terminal state and worktree removal. Reopen moves `closed` / `closed_no_changes` -> `active` through `fsm.TransitionWorkstream` and does not revive an old singleton owner. Remove confirms its workflows stopped, refuses an agent still flushing or a project docs writer, and deletes its records atomically while preserving stories, other workstreams and the lineage of merged work. |

**What a reject or feedback will do.** The `reject` row's note comes from the
decision the reject route takes (`withRejectScope`): at a merge-gate stop it
appends one FIX and the run re-runs the merge gate; on a finished plan
(`active`, `ready_to_merge`) it appends a FIX from the selected final-review
findings and the guidance; at `pr_open` / `pr_approved` the same, with the PR
kept open; otherwise it names the next undone micro-commit the run retries with
the guidance, appending no FIX. Feedback appends to the standing directives later
agent stages read, retrying nothing and adding no FIX; while a review judge's
verdict gate stands, sending it resolves the ruling.

**Reopen.** `POST /workstreams/{id}/open` (`hashd open`) first checks whether
`<id>` is a story form (`ResolveStoryRef`, with fuzzy suggestions from the
shared resolver). When it names a story in `abandoned` or `abandoning`, reopen
takes the story path; completed story references (`implemented`,
`closed_by_person`) are refused with `open.state` before falling through, while
legacy workstream IDs and non-terminal story references fall through to the
workstream path unchanged.

On the story path, reopen refuses with a structured `open.*` Diagnostic and
changes nothing when: the story is `abandoning` (names `hashd close` to finish
abandonment), `$.requirement_met` is set (a `--no-changes` close met and burned
its requirement), the story is an Arc, the story is an Arc child whose Arc
(`arc_number`) is terminal or `abandoning`, or `abandoned_from` is unrecorded
and cannot be derived from prior `story_changed` lifecycle history (no target
position is guessed). When the story still owns a retained closed
workstream (`GetWorkstreamForProjectStory` by `story_number`), reopen uses
`last_commit_sha` when set. Otherwise it follows the latest tracked commit
through recorded branch rewrites in order, counting a discard only when
confirmed. With no recorded commit it uses `base_sha`.
If the workstream has `pr_number`, reopen reads the PR once before
`LockProjectLifecycle` through `ForgeFor` (`story.UserID`) and `GetPRStatus`:
an open PR whose head equals the recorded revision is kept untouched and named in the
response (`pr_number`, `pr_url`, `pr_state`); a merged PR refuses
(`open.pr_merged`) naming the merged PR and explaining that the work already
landed outside this story so the story stays abandoned; a
closed PR refuses (`open.pr_closed`) with help to reopen it on the forge; an
open PR at another head refuses (`open.pr_head_mismatch`) naming both heads;
an unreadable PR or forge resolution failure refuses (`open.pr_unreadable`)
surfacing the forge's credential or access Diagnostic; and every refusal names
the PR, observed state and head, and a `WorkstreamOpen` retry step. Under
`LockProjectLifecycle`, reopen confirms `pr_number`, the recorded revision,
and the resolved repository path did not change since that read
(`open.pr_changed`), takes
workstream execution admission (`open`, admitted for `abandoned` stories and
refused for `abandoning` ones) for the whole operation, and resolves the
recorded revision. For a
placed workstream (`workplacement.Current` with an epoch), the server never
inspects its checkout: reopen refuses before dispatch when the runner is
withdrawn (`open.runner_withdrawn`) or offline (`runner.offline`, naming the
runner), and otherwise dispatches the `restore` operation of `activate_worktree`
(exempted in `RunnerStartAbandonedRefusal` for `abandoned` stories, never
`abandoning` ones) on the owning runner at its current placement epoch. On the
runner, `restore` verifies or recreates the branch at the recorded revision on
the runner's clone without fetching (local branch, origin tracking ref, or local
commit object; refusing a diverged branch or missing revision with the exact
runner fetch command), runs the staleness gate against the target branch
(`--force` bypasses only that gate, rolling back any recreated branch before
creating a checkout when refused), reuses an existing checkout only when it is
on that branch at that revision (never deleting or resetting it), and persists
pending setup before creating a missing checkout via
`runnerworkspace.Worktree.PrepareWithResult` only once the branch exists at the
revision. For an unplaced workstream, reopen checks the recorded
revision on the server repository without fetching -- using a local branch at
the revision as-is, refusing a diverged local branch (`open.branch_diverged`,
naming both revisions without moving it), recreating a missing branch from
`refs/remotes/origin/<branch>` at that revision or a local commit object
(`cat-file -e <rev>^{commit}`), or refusing with the exact server fetch command
-- and runs the staleness gate (`--force` bypasses only that gate). It creates,
inspects and reuses no server checkout, and records the worktree column
unchanged; its checkout is prepared on the runner assigned to it. In one write
(`reqs.WithStory`), it runs
`fsm.TransitionStory` through `reopen` to
`fsm.StoryReopenPosition(abandoned_from)` (`implementing` / `approved` ->
`approved`; `draft`, `draft_failed`, `already_done`, `pending` -> same state; `queued` /
`drafting` -> `queued`), clears `closure` (preserving acceptance criteria,
plan, decisions, history and the abandonment timeline), and for a retained
workstream transitions the workstream `closed` / `closed_no_changes` -> `active`
through `fsm.TransitionWorkstreamReopen` (after the story transition so
`StoryAbandoningRefusal` passes), restores the story's forward link via
`LockStoryToWorkstream`, and records `state_changed` alongside `story_changed`
with reason `"reopened"` (both published after commit). The checkpoint,
implementer session and runner claim cleared at abandonment are not restored; a
story abandoned from `implementing` or `approved` lands at `approved` with an
active, held workstream (`laneHoldingStory`) whose next run fires `start_impl`
through `startAcceptedLaneStory`. Restoring to `queued` renews
`drafting_started` and dispatches planning after commit; a refused dispatch is
recorded through `storydeps.RecordDispatchFailure` and reported in the
response. A restored `pending` story whose prerequisites are already met is
released by the `RecoverStrandedPendingStories` sweep.

On the workstream path, `POST /workstreams/{id}/open` validates the state,
branch and staleness gate, then moves the workstream
`closed` / `closed_no_changes` -> `active` through `fsm.TransitionWorkstream`
(`fsm.TransitionWorkstreamReopen`), keeping the recorded worktree column
unchanged, clearing `closed_at` / `close_reason`, advancing the command
generation, retiring any parked run row and recording `state_changed` in one
write (published after commit). It creates, inspects and reuses no server
checkout. `StoryAbandoningRefusal` refuses reopening a workstream whose story
is `abandoning` or `abandoned`.

**Go's availability.** A workstream's detail, snapshot and available-actions
reads carry a `run` capability row: whether a plain `hashd run` is eligible to
attempt now. The server answers it from the run route's own side-effect-free
checks, in the route's order and with its early returns, so a refused row
carries the words the press would be refused with. An available row may carry
a `note` saying what the press does beyond starting a run: resuming a run
parked at a restart hold, rechecking a base whose tests were failing, or
retrying a judge ("Go retries the <judge> judge if the branch is unchanged
since the stop."; see Judge-failure stop).
Available is not a guarantee: agent and credential preflight, the baseline
recheck and the workflow singleton decide at the press.

**Rebase.** It moves the
story's branch onto the base branch the story recorded when it started --
`base_branch`, never the project's current default -- on whichever runner
holds the story; the local runner and a remote one run the same `story_rebase`
stage. It is its own stage, `rebasing`, entered by `start_rebase` from
`implementing`, `ready_to_merge`, `final_review_with_concerns`,
`merge_test_failed`, `pr_open` and `pr_approved` under `no_active_work` (so
an implementing story only while it is blocked, failed or idle, and no
publish or merge is running), `worktree_exists` and `has_recorded_base`. From `implementing`, `no_unfinished_implementation` also
requires a boundary between micro-commits: a retained implementation attempt,
including a restored checkpoint without a commit body, refuses until its plan
step is done. Reconciliation keeps that attempt marker through verification,
review and publication. The
Diagnostic names the attempt and offers Run to finish it, or
`hashd reject --reset` to discard it: the reset reads the same attempt,
restored or not, and with none to discard it says so. `active` has no rebase edge.
The stage is left by the `rebase_return_*` row to the state it was
admitted from, landed or undone -- or, when its first step provably never
reached the rebase body, returned without an undo -- PR or not -- to `pr_open` instead only when
it landed on an approved PR (`pr_approved`), whose approval the rebased head
makes stale, as a pr push withdraws it. Every other state is refused with
a typed Diagnostic (`rebase.state.<state>`) naming the state and the way
forward; `rebasing` itself is refused (one rebase at a time). The CLI
confirms first and, without a terminal, refuses unless `-y` is given. A
forge_autocomplete PR's auto-merge is withdrawn before the stage is entered.

- The rebase runs on the story branch in its runner-owned checkout,
  preserving setup artifacts and its code-index identity. Before changing
  anything it records the original tip under `refs/hashd-rebase/<workstream>/`.
  Uncommitted work -- staged, unstaged and untracked nonignored files -- then
  becomes one hashd-made WIP commit on the story branch, marked
  `Hashd-Carried-Work: wip`, recorded as a `carry_uncommitted` commit intent
  and as the `wip` ref, before replay. It uses plumbing (no commit hooks) and
  is never pushed. A clean checkout makes no WIP commit. Unsupported sparse,
  submodule, filter and lossy conversion cases, and a staged change whose
  file is back at the tip (the WIP commit of the files would lose it), are refused before
  anything changes; ignored paths that the fetched base would overwrite are protected
  before replay. The rebase replays commits only, with Git's own defaults: a
  WIP commit whose content the base already holds is dropped like any other
  emptied commit. Git replay and accepted conflict resolutions decide the
  WIP commit's content. The refs are forgotten after the server acknowledges
  landing.
- A completed conflict resolution whose push is refused only because the base
  moved is kept, including carried uncommitted work. Its recorded base follows
  the landing, and a fresh rebase continues through the same admission and gates.
  At most ten consecutive refusals continue; the eleventh keeps the work and
  stops for a person. AI-resolved work uses the AI conflict path on the
  successor; a hand-resolved conflict still waits for a person. A known ordinary
  push refusal retains the undo behavior. An uncertain push keeps its
  evidence for recovery, which never pushes. The server accepts the landing,
  return state, continuation ordinal and notice together before active refs go.
- A conflict with build-owned paths only is healed: with a WIP commit, each
  takes the base's copy and nothing is regenerated -- the next commit
  regenerates them, behind the merge gate's drift check; without, as a
  publish heals. Any other conflict stops the stage, waiting: git's rebase is
  left stopped on it in the working checkout, and the stage reads `blocked`.
  The operator may fix the files there by hand and say Go (`rebase_continue`) -- refused, naming them, while a
  conflicted path is unmerged or holds a conflict marker -- or resolve it with
  the conflict agent (`rebase_resolve`). The agent resolves cross-file integration changes, stages the work, and
  continues the rebase to completion. With uncommitted work it keeps the WIP
  commit as the last commit, alone, and leaves regeneration to the next normal
  commit. Failed or interrupted AI resolutions abort the rebase. An AI retry
  replays the rebase's input tip (the WIP commit, or the original tip) onto the
  recorded base instead of restoring an intermediate stop; failed attempt edits
  are discarded. The recovery refs keep the story's original committed and
  uncommitted work.
  A later commit that conflicts stops again. Conflict markers are refused, and
  landing refuses a WIP commit the resolution did not keep at the tip.
  Manual continuation remains supported and its resulting history is verified
  before landing.
  A rebase hashd starts itself to continue an AI resolve whose push the base
  moved under (see the resolve's publication-failure exit) does not wait on a
  conflict: each one is recorded and taken to the conflict agent at once, as
  `rebase_resolve` would, after the same hold boundary ("before resolving a
  rebase conflict"). A resolution that cannot complete, or leaves conflicts
  standing, waits for the operator as above.
- Landing finds the WIP commit by its trailer among the rebased commits: at the
  tip, or absent when replay dropped it -- accepted only when following the
  replay pairs every rebased commit with an authored pick, through clean picks
  and stops hashd continued (its own continue or the build-owned heal's,
  or a stop it went on from with nothing to commit), and either the rebased
  tip already holds the recorded WIP commit's change or hashd went on from the
  WIP commit's own stop at the tip with nothing to commit (its accepted
  resolution, the base's build-owned copies included). A missing trailer
  alone proves no drop: a commit hook, a reword or a squash also loses it. A trailer commit below the tip, more than
  one, or an unproven drop refuses the landing without changing anything. Landing pushes
  only the WIP commit's parent, the rebased branch, with the original remote
  lease; the WIP commit is never pushed. It then soft-resets the WIP commit:
  one ref transaction moves the local branch to the rebased tip and records
  that move, touching neither index nor files, so the work comes back staged
  with its files unchanged. The soft reset is recorded as
  `carry_uncommitted_unwind`. Durable checkpoints let retries finish an
  interrupted landing, and a `landed` ref survives until the workflow records
  the new base and acknowledges the outcome.
- Undo (`hashd cancel <story>`) aborts the owned
  Git rebase and restores the pre-rebase tip with the work uncommitted: the
  checkout's files and index are put back to the WIP commit's tree (no write
  when the branch still stands on the WIP commit), and the branch moves back
  to its original tip, recorded as `carry_uncommitted_unwind` when a WIP commit
  was made, leaving the work staged. After confirmed publication or local landing, undo finishes landing
  instead; it never reverses the remote branch. An uncertain push keeps all
  recovery refs and stops until origin confirms the old or proposed tip.
  Recovery accepts known restoration checkpoints; unknown later edits are kept
  and reported, not overwritten. A failed undo leaves the story at `rebasing`.

  Other stages recover an unfinished rebase before working, including an owned
  detached Git rebase or an interrupted branch movement on the same runner.
  A landing whose new base the server has not recorded still stops other stages
  with `rebase.landing.unrecorded`. Explicit workspace rebuilds remove active
  operation refs, while closure cleanup releases retained resolution
  checkpoints. Old-format operations -- a scratch branch, or the earlier
  layered carry's records -- must be completed or cancelled with their original
  version; they are refused without mutation after upgrade.
- Each rebase records a `story_rebase` transformation (SPEC.md), and a landing
  moves `base_sha` to the commit it rebased onto, only from the value it was
  dispatched with. The final review is not current afterwards, and the tests
  run again on the next run.
- The ops root's move (M029) and the local runner's storage move (M030) each
  count a story at `rebasing` as open work, its workflow open or gone.
- Moving a story from an offline, unfenced runner can end its own run when it has acknowledged a boundary between stages or when its open work belongs to the departing placement. An attempt the old runner started without reporting a result does not hold this move, before or after the stage deadline: the move ends it, and the runner's later result is refused as fenced. The move names the unfinished micro-commit and asks before discarding it. The old checkout's uncommitted edits and session stay behind. The move closes the exact run, retires its context and makes the old attempt stale. Go starts a fresh run on the destination from published work or the recorded base. A parked published decision stays on the workstream.
- A story at `rebasing` is not moved to another runner, nor rebuilt in place by a confirmed move to its own runner, until its rebase is published or cancelled: until it lands, the rebased branch and any conflict resolution exist only in its checkout on its current runner. The move is refused `placement.rebase_unpublished` and changes nothing; its help names how to publish (wait for a running rebase to land, `hashd rebase <story> --ai-resolve`, Go after a fix by hand, or the continuing action its standing record names) or cancel (`hashd cancel <story>`).
- A story not at `rebasing` whose base-moved rebase resolution is kept on its current placement (an outstanding `refused_base_moved` landing with `continue_with: rebase`, not yet `fulfilled` or discarded, recorded on its current runner and placement epoch) is refused `placement.confirm_discard` on an unconfirmed move to another runner (`confirm_discard` / `-y` not set). The refusal is judged under the move's write lock right after the `rebasing` check and changes nothing; its help names "Rebase again" (`hashd rebase <story> -y`) to keep the resolution and continue from it on that runner when connected, or a confirmed move to another runner (`hashd story runner set <story> <runner> --yes`) to discard it. An unconfirmed move to the runner the story is already on stays a no-op; a confirmed move to that same runner is refused `placement.rebase_same_runner` under the same write lock and changes nothing (placement, epoch, checkout, landing record and standing stop stay untouched, and no placement event is recorded), because a move to the runner the story is already on rebuilds nothing and cannot discard the resolution there, with help to keep it via "Rebase again" (`hashd rebase <story> -y`) or discard it by moving to another runner with `--yes`. Only a confirmed move to another runner discards the kept resolution and retires its landing record in the same write transaction, never as a publication, and records a `story_rebase` `discarded` (`operation_discarded`) notice in that transaction (published after commit) that replaces the base-moved stop and names the full resolved commit and the runner it was on, so a later `hashd rebase` starts fresh from the destination's checkout and later publications do not mark the discarded record `fulfilled`.

Story-rebase outcomes on the standing record (`story_rebase` operation
results, read as **Stopped-operation records** describes):

| Outcome | Stands | Error or notice | Replaced or retired by |
|---|---|---|---|
| Landing: `succeeded` carrying the landing's facts (`operation_landed`) | from the landing's acceptance, at the state the story returned to; where the rebase recorded a stop after that acceptance -- its reply lost, or a cancel -- the undo that finishes the landing records it again, declaring no second code change, so the landing stands over that stop | notice, stating the full base commit it landed onto, whether it was pushed, whether its carried uncommitted work was restored, every generated file that kept the base's copy, and the base-moved continuations before it | a newer `story_rebase` row other than a publication's confirmation; a newer declared code change (classed `invalidated_by: code_change`), never its own, recorded with it |
| Returned refused, failed or unresolved rebase: `failed`, with its refusal's own source where it has one | from the stop, recorded again by the return once the rebase is undone, so it stands at the state the story returned to | error, stating why it stopped, that the story is back at that state with its branch and uncommitted work as they were before the rebase, and `hashd rebase <story> -y` unless its own help names that; every help line, explanation, output tail and Diagnostic it recorded is kept | a newer `story_rebase` row; a newer `succeeded` row of any operation |
| Returned refused landing: `failed` | from the landing step's refusal, recorded again by the return | as the returned rebase | as the returned rebase |
| Returned push refused for a reason other than the base moving: `failed` | from the push's refusal, recorded again by the return | as the returned rebase | as the returned rebase |
| Returned interruption: `failed`, "rebase was interrupted before completing" | from the workflow's ending, recorded again by the return | as the returned rebase, the interruption its explanation | as the returned rebase |
| Returned cancel: `cancelled` (`operation_cancelled`), "rebase was cancelled before completing" | from the person's cancel, one while the rebase waits on a conflict included, or a close that ends the rebase first -- at `rebasing` while the rebase is undone, then recorded again by the return, so it stands at the state the story returned to; a continuation rebase's cancel leaves the unlanded stop in its place | notice, stating that the rebase was cancelled, that the story is back at that state with its branch and uncommitted work as they were before the rebase, and `hashd rebase <story> -y` | a newer `story_rebase` row; never another operation's success, which sweeps faults only |
| Discarded on placement move: `discarded` (`operation_discarded`) | from a confirmed placement move to another runner that discarded a kept base-moved rebase resolution, written in the move's transaction and published after commit so it replaces the base-moved stop | notice, stating that the move discarded the resolved rebase and naming the full resolved commit and the runner it was on | a newer `story_rebase` row; never another operation's success, which sweeps faults only |
| Conflict waiting: `failed`, the conflict's record | while the rebase waits on a conflict for Go or AI resolve, the story at `rebasing` | error, naming the conflict and how to take it on | a newer `story_rebase` row, such as the next conflict's, the landing, or the stop that ends the rebase |
| Undo failed: `failed`, `rebase.undo.failed` | from an undo that failed on the runner, the story kept at `rebasing` | error, with `hashd cancel <story>`, which runs the undo again | a newer `story_rebase` row: the landing an undo finishes, or, once the story returns, the stop that ended the rebase, recorded again -- or, with none beneath it, a `returned` row, which reaches neither surface; a newer `succeeded` row of any operation |
| Landing not recorded: `failed`, `rebase.landing.unaccepted` | from a landing the server did not accept, the story kept at `rebasing` | error, with `hashd cancel <story>`, which finishes recording it | as the failed undo |
| Return refused: `failed`, `rebase.return.refused` | from an undone rebase whose return was refused, the story kept at `rebasing` | error, with `hashd cancel <story>`, which returns it | as the failed undo |
| Continuing: `continuing` (`operation_continuing`) | from a base-moved refusal of the landing's push, the 10th in a row at most, while hashd continues with a fresh rebase from the kept revision | notice | a newer `story_rebase` row, such as the continuation's landing, its stop or the publication's confirmation; a newer declared code change (classed `invalidated_by: code_change`), such as the continuation's own publication |
| Limit stop: `failed`, `rebase.push.base_moved_limit` | from the 11th base-moved refusal in a row, once the story has returned, with nothing continuing it | error | a newer `story_rebase` row, such as the "publication was confirmed" row once another operation's publication fulfills the series; a newer `succeeded` row of any operation |
| Unstarted stop: `failed`, `rebase.push.base_moved_unstarted` | from a continuation recorded and never confirmed started | error | as the limit stop |
| Unlanded stop: `failed`, `rebase.base_moved_unlanded` | from a continuation rebase that left rebasing without landing -- undone, cancelled or refused -- recorded by the leave in place of the rebase's own returned stop, whose reason it names, so it alone stands at the state the story returned to | error | as the limit stop |
| Publication confirmed: `succeeded`, "The resolved branch's publication was confirmed", marked `publication_confirmed` | never: it is not an outcome of its own. It is recorded when another operation's publication -- a push, or parity that pushed nothing -- fulfills the series' refusals | neither; it still counts as a success for the sweep | not applicable. It replaces no landing, of its series or another; any other older `story_rebase` row it replaces as a newer row does, which is how a continuing notice retires when the publication declared no code change |

The stop that ends an unlanded rebase stands once the story is back: the
return records it again, passing over the records about the rebasing stage
(a failed undo, a landing not recorded, a refused return), so a cancel after
one of those leaves the rebase's own stop standing, not that record. Where only
such records stand, the return retires them with a `returned` row, which
reaches neither surface, so no generic record of the return stands. A
continuation rebase's own stop gives way to the unlanded stop, which names it.

A landing that publishes fulfills every outstanding refusal in its own write
without recording a confirmation under `story_rebase`. A landing that publishes
nothing leaves its series' refusals owed, so a later publication's confirmation
can follow it; the landing still stands.

Workstream removal deletes its guidance, events, transcripts, runs, usage,
commit records, clarifications and conversations with its row, and marks its
story's reviews superseded (`reviews.superseded_at`) rather than deleting
them, so no workstream reads them again; reviews with no story are deleted.
Close and retry retain them. Removing a `merged` workstream whose story is `implemented`,
or that has no story, keeps its lineage -- commit records, intent captures, and
the clarifications, guidance, saved prompts and events they name -- and its
workstream ID stays reserved: a later story that would take that ID is given
the next numbered variant (`<id>_1`, ...) with its own branch and worktree
([Retention on removal](docs/LINEAGE.md)). A story run treats an ID held by
another story's workstream, live or closed, the same way: it takes the next
numbered variant and leaves that workstream alone, and it replaces only its own
closed row. A row another story, or none, takes under that ID while the run is
claiming it refuses the run, naming its story, and leaves that row untouched;
retrying the run picks a free name. It does not cancel another workstream's documentation update.

### Usage-limit failures

An agent call that hits its account usage limit may make one immediate second attempt within its attempt budget. If it succeeds, work continues. If it fails, the run ends with the final attempt's error and releases its slot. An operator can switch accounts or agents and use `hashd run` to try again. Account marks are informational. Runs started on this release create no quota timers. When upgrading from a release with reset timers, follow the legacy timer cleanup in [Architecture](docs/ARCHITECTURE.md#failure-catalogue).

### Needs-sign-in failures

A run whose forge or git call is refused because the bound account needs a
sign-in fails where that call was refused: at provisioning, or partway
through at the stage that made it. Its `run_failed` carries the failure code
`forge.needs_sign_in`, and its standing error names the owner, the credential
key, the account and the reason, with help to sign in for that key or store
a static token for it. At provisioning the refusal goes through the
provisioning failure writer: the workstream stays at `provisioning` with its
`provision_error`, and that standing error carries the classified record. The
workstream reads runtime_status `failed` and keeps the normal failed-run
actions. There is no in-run wait and no blocked
status. A transient token failure is not this failure: it is an
infrastructure error the activity retries.

A run that fails this way records, with its failure, one
retry triggered by sign-in: it names the owner, the credential key and the
account, has no reset time and uses no timer. The failure says hashd retries
the run once when the owner can use that key again, and an operator
workstream/story action supersedes the retry on the same terms as other run retries. A
failure at provisioning records it too, with the failure, whether the
refusal came from the server's clone or fetch, a runner's acquisition or a
baseline command's credential. A failure publishing to the open PR records no
retry: at `pr_fold_publish` (the run's own PR push), or in the commit stage's
push of a fix to the PR, whose help names `hashd pr push <ws>`; a checkpoint
push keeps its retry. Neither do merge, PR create and PR push, which a person
starts and hashd never retries by itself. Their failure carries the sign-in
failure, and its help names, after the sign-in steps, the command that starts
the operation again: `hashd merge <ws>`, `hashd pr create <ws>`, or `hashd pr
push <ws>` (with `--sync` when the push was a sync).

The retry fires after a credential write for the owner commits: a successful
sign-in, an account reuse or bind, or a stored static token for the key.
Whether the key is usable is read from stored state only, never from the
identity provider or the forge: the key is bound to an account recorded as
usable (a rebinding to another account included), or the owner stored a static
token for it. It fires once, in every autonomy mode, through normal
run dispatch, and records a `sign_in_retry` result. A run
whose own workflow is still closing keeps its retry until it has closed.
Housekeeping fires a waiting retry whose key is already usable, and reports a
spent one with no recorded result as unconfirmed without sending it again. An
operator action, a newer run or a closed workstream supersedes it; a retried
run that fails the same way records its own new retry.

Two credential removals retire a waiting sign-in retry once they commit, with
a failed `sign_in_retry` result that says why and names `hashd run <ws>` to
start the run again: a logout of that key (`DELETE /forge-tokens/{host}`)
retires the owner's retries on that key in every project, and the owner's
removal (`DELETE /users/{email}`) retires all of theirs. The failure stays. A
retry is dispatched only on its credential as stored at that moment, and a
logout or a removal never lands between that check and the dispatch: a removed
owner's retry is retired there instead, and one whose key no longer reads
usable waits. A logout retires only the retries whose failure came before it. What the removal's own pass cannot retire, housekeeping retires
from the recorded removal. A logout is best effort (operator ruling,
2026-10-24): if its pass is lost to a crash or a failed write, the retry waits
on a key that reads unusable, and a later sign-in to that key may fire it once;
logging out again retires it. A `retired` retry is never dispatched, recovered
by housekeeping or revived by an operator action. Storing a static token or
rebinding the key is a trigger, not a retirement.

### Server-unavailable failures

A runner stage that ended on the server's own 503 answer to one of its calls
fails with `server.unavailable`, unless the server's answer named a code of its
own other than a transient one (a 503 carrying a transient code still fails
with `server.unavailable`); nothing else makes a failure wait, not Temporal's default retryability nor
the runner's default retry flag. The failure records one retry, as a sign-in
failure does, with no reset time and no timer. Each housekeeping sweep
dispatches it through the same dispatcher, once the failed run's own workflow
has closed and while no restart hold or reservation of the workstream stands,
and records an `available_retry` result. The run it dispatches starts the
stage again from its start and is the check: if the server answers 503 again it
fails with its own new retry, so the workstream waits sweep by sweep. Its
standing error says hashd runs it again when the server can serve it. A failure
publishing to the open PR records no retry. An operator action, a newer run or
a closed workstream supersedes it, and `hashd run <ws>` runs it at once.

A finished stage's result and evidence are saved in the runner journal before
delivery. Transport failures retry the identical uploads and result on the
reconnect schedule, including after runner or server restart. The
execution deadline does not discard finished work. The server's existing
execution fences still decide acceptance: a stale result cannot advance work,
and its evidence and refusal remain retained. A non-fencing refusal stays
pending and is reported. The stage is never executed again to deliver its result.

### Recovery from Crashes

A process crash may be absorbed by the owning workflow's activity retry. If the
workflow closes without expected completion evidence, the workstream can report
`interrupted`; a human-gate park with a recorded blocked result is not an orphan.
Recovery follows the current state and guards:

- **`hashd run <id>`** — re-dispatch in place. The runner picks up where it left off. The engine tolerates leftover staged changes and injects them as context for the next implement attempt; session resume is attempted; clean fallback exists.
- **`hashd reset <id>`** — rewind to an earlier stage, discard partial work.

There is no "stuck" state — `interrupted` is recognized and recoverable: the FSM preserves the phase, and `hashd run` is the canonical resume.

## Publish and Conflict Resolution Paths

PR creation, explicit push, merge-for-PR, PR-open auto-rebase and approved-PR
merge all publish branches, but their failure exits differ. A publish refusal
does not imply a transition to `merge_conflicts`. The table below records the
actual parks; [implementation paths](docs/DIFF.md#publish-and-conflict-resolution-paths)
map those outcomes to the code and clients.

### Where each path lands when it cannot finish

| Path | Rebases onto base | On rebase conflict | Lands at |
|---|---|---|---|
| `pr create` (`RunPRCreatePush`) | yes | returns an outcome | **no transition** -- stays put |
| `pr push` (`RunPRPush`) | yes | returns an outcome | **no transition** -- stays put |
| merge-for-PR (`RunMergePushForPR`) | yes | `FailMerge`, no `TargetState` | **`ready_to_merge`** (`fail.go:60-62`) |
| approved-PR merge (`MergeApprovedPRLocked`) | yes, via `PrepareRebasedBranch` | transitions on `pre.Conflict` | **`merge_conflicts`** (`pr_workflow.go:635`) |
| PR-open auto-rebase (`RebasePRBranch`) | yes | returns `false` on `BranchSyncConflict` | **no transition** -- stays put |
| merge gate (`runflow`) | yes | parks | **`merge_conflicts`** |
| ai-resolve (`resolve.go`) | yes | the conflict agent; `failTo` when it cannot resolve | **`merge_conflicts`**; a resolved tree whose verification fails, **`implementing`** when recovery schedules a FIX (or finds one bound and undone before publishing), else **`merge_test_failed`** (`parkVerification`); a resolved, verified tree whose push fails, **its origin** -- `implementing` for an interrupted merge gate, else `pr_open` or `ready_to_merge` (`pushIfRemote`), unless a push rejected with no identified cause fails its re-run verification, which is recovered the same way |

A `pr push` that lands routes on the status captured when it was dispatched, not on a read taken after the push: from `merge_conflicts` it moves to `pr_open` via `push_for_pr`, and from `ready_to_merge` or `final_review_with_concerns` via `create_pr`, each as a transition from that dispatch-time status. If the workstream has left that status by the time the push lands, the push changes no state, records a failed `pr_push` outcome naming both statuses, and still declares whether the branch moved on origin. A workstream already at `pr_open` is where the push would have put it, so the push lands as a success.

Three paths reach `merge_conflicts`, and they differ by who starts them,
not by who performs the transition -- every one of these transitions is
executed by server code, so "system-driven" is only meaningful about the
invocation.

Exactly one is system-invoked: the merge gate, which runs inside the
runner cycle with nobody asking. The other two are operator-invoked.
`ai-resolve` lands back in `merge_conflicts` when it
cannot resolve a conflict; a resolved tree that fails verification is handed
to a planned FIX at `implementing`, or lands at `merge_test_failed` when none
is scheduled. A resolved, verified tree whose push fails is a
publication failure, not a conflict: the resolve records it by the kind git's
own result establishes -- a deadline kill, hashd's own refusal, a remote lease
or ref rejection, an authentication or transport failure, or a push with no
identified cause, such as a declining pre-push hook -- keeps the resolved
commits on the local branch and leaves `resolving` for where it came from. A
push with no identified cause is then verified once (see "A rejected push is
verified once" below): it lands at `merge_test_failed` instead when that
verification fails, and when the gate's own command passes it is pushed once
more on the same head, taking the success exit if that push lands. A resolve that interrupted the runner's
merge gate returns to `implementing` through `resolve_resume_run` with the
`merge_gate` substage kept and no run started, so `hashd pr push` (when a PR
exists) and then `hashd run` still take the branch through the gate and final
review; otherwise it lands at `pr_open` (`resolve_success`, retry `hashd pr
push`) or `ready_to_merge` (`resolve_success_no_pr`, retry `hashd merge`).
One refusal continues instead: a push the stale-base guard refused only
because the base moved while the resolve worked records no publication
failure. The resolved commits stay as they are, an `ai_resolve` record with
outcome `continuing` names the kept revision, how the workstream continues and the
attempt, and the workstream takes the same exit. A runner-origin workstream goes to
`implementing`, from which the resolve workflow starts the ordinary run
(`ResumeWorkstreamRun`, bound to this landing's exact successor), whose sync rebase takes the new
base. Any other workstream goes to `pr_open` or `ready_to_merge`, from which the
resolve workflow starts a fresh story rebase through the `hashd rebase
<story> -y` admission, from the kept resolved commits: it rebases onto the
current base, takes any conflict to the conflict agent at once (see
**Rebase** above), lands, publishes, and returns the workstream to the state it was
admitted from. It never merges: a `ready_to_merge` workstream stays there. That
rebase's own admission into `rebasing` does not begin a new series. Up to 10
such continuations in a row are taken, counted once per accepted landing in
the durable parent/child series;
the 11th refusal records the stop as the standing failure, with the kept
revision and `hashd run <story>` or `hashd rebase <story> -y`, takes the same
exit and starts nothing. Confirmed publication fulfills the series; an operator's
run, rebase, resolve or PR push begins a new series. Replaying the limit stop
never resets it. A resolve that stops after
recording a continuation and before the run or rebase is confirmed started
-- a refused or lost start, a crash, a lost result, a cancel, an interrupted
workflow -- has that notice replaced by a standing failure
naming the kept revision, `hashd show <story>` and `hashd run <story>` or
`hashd rebase <story> -y`; the resolved commits stay kept. A rebase
continuation that starts and then leaves without landing -- undone,
cancelled or refused -- has the notice replaced the same way, with the reason
it ended, so the workstream never reads as continuing while nothing is. Every other push failure keeps
the publication-failure exit above. The durable landing owns publication and
acceptance: recovery reads it, and the snapshot self-healer refuses to infer
completion from a clean checkout while it is pending. `MergeApprovedPRLocked` is
`hashd merge` on an approved PR, whose pre-merge rebase conflicting is the one
operator route that *enters* the state from outside it -- it transitions with
an empty trigger, resolved source->dest, and is declared as such in
`emptyTriggerSites`.

Every other operator verb behaves differently. An operator who hits a
genuine conflict through a *publish* verb -- `pr create`, `pr push` -- is
left in the state they started from, with the conflict correctly
detected, the worktree correctly restored, and no verb that advances.

### Build-owned conflicts

Regeneration subsumption -- taking `--theirs` for a conflicted path and
proving the build rewrites it -- is one implementation,
`RebaseSubsumingOwned` (`mergeflow/owned.go`), and three kinds of caller
reach it: the merge gate (`runflow/mergegate_regen.go`), the AI resolver
(`mergeflow/resolve.go`), and the publish paths, which pass an optional
`heal` into `syncBranchOnto`.

The publish paths build that heal with `HealWithinBudget` from the
project's merge profile; `pr create`, `pr push`, merge-for-PR, and the
PR-open auto-rebase all supply one. When the profile cannot be resolved
the heal is nil and the older behaviour stands: every conflict parks for
a human.

The heal is consulted ONLY after a rebase has already conflicted and been
aborted -- a clean rebase never runs a build. It completes the rebase
when every conflicted path is build-owned on both sides, using the same
predicate as the gate and the resolver, and parks (tree restored, exactly
as without heal) when any path is not. It runs under its own budget, so
an over-long build sequence parks with its reason stated instead of
running into the activity's deadline.

A workstream carrying regenerated artifacts (any change to the REST
surface regenerates `server/contracts/openapi.json`) can therefore
publish while base has also moved that file, provided the build owns
every conflicted path. Before the publish-path heal existed this was a
hard gap on every publish verb.

A path the base stopped committing is not a conflict to subsume or park:
at every stop of every one of these legs (and of `hashd rebase`'s
continue), a path the side being rebased onto deleted ("DU"), does not
hold, and ignores in its committed `.gitignore` takes the base's deletion
(`mergeflow.DropBaseIgnoredDeletions`; the branch's copy stays on disk,
ignored, for the build to rewrite). The base's committed rules alone
decide it -- a global excludes file, `.git/info/exclude` or a replayed
commit's own rule never do. A replayed commit that added such a file
applies cleanly and would track it again; where the leg knows the
branch's tip before the rebase, the "Regenerate after rebase" commit
takes it back out of the index when that tip did not ignore it
(`mergeflow.UntrackBaseIgnored`), so a file a project force-adds under a
rule it already had stays tracked.

### Operation ownership and dispatch

Defined sub-FSM progression and parent exits appear in the
[substage contract](#substage-sub-fsm). In-place operations and cross-stage work
still need explicit ownership; an unchanged macro state does not establish idle.
The implementation inventories, including their known historical gaps, are in
[Architecture](docs/ARCHITECTURE.md#workflow-visibility-and-dispatch-inventory).

### Invariants the publish paths enforce

- Publishing and no-op publishing reconcile PR tracking; an existing link must
  remain reachable through the appropriate PR actions.
- Publication refuses a branch behind its base. Paths allowed to rebase do so
  first, and the PR push rebases again once if the base moves before its check;
  commit-stage auto-push must not rebase and refuses instead.
- Publish/resolve paths verify the checked-out branch before rebasing it. This
  is not universal enforcement: the merge-gate rebase/regeneration sites still
  rely on runner ownership, as recorded in the [implementation inventory](docs/DIFF.md#invariants-the-publish-paths-enforce).
- Never force-push the default branch or use bare force. The lease uses the
  existing tracking ref; if missing, one fetch primes it from the current remote
  tip. An absent remote branch requires nonexistence. Refreshing the base does
  not refresh that branch lease. The one-time priming is weaker than a previously
  held lease, and a failed fetch cannot silently become an empty expectation.

## Automations

An automation names a standing condition (a standing kind or failure code) and
a built-in action to run when that condition stands on an item. Its trigger is
raised by an alert (see Alerts): a raise on an item hands the engine its
condition, the event's kind and failure code, and each housekeeping sweep
hands it the conditions of every workstream's active alerts, from which a
deferred automation is retried. It never withdraws, suppresses or retires a
condition, and the action runs as the item's owner in both modes. Implementation:
[Architecture](docs/ARCHITECTURE.md), the automations engine.

```mermaid
flowchart TD
    COND["Event\nan operation or run stop on the item"] --> RAISE["Alert raise\nthe event's kind and failure code"]
    RAISE -->|"observation: the raise,\nor the housekeeping sweep"| GUARDS{"Guard checks\naction's run open? unit consumed?\nworkstream with an open PR?"}
    GUARDS -->|"run open, or unit consumed"| NONE[Nothing this observation]
    GUARDS -->|"story, or no open PR"| RECORD
    GUARDS -->|pass| OWNER{"Owner check\nowner's forge credential\nas resolveForge decides it"}
    OWNER -->|"can act"| DISPATCH["Dispatch\nautomation:{project}:{ws}:{action}"]
    OWNER -->|"cannot act: no forge call"| RECORD
    DISPATCH --> RECORD["Run record\nautomation_run event on the item"]
    RECORD -->|"deferral path: deferred,\nretried from the next housekeeping sweep"| GUARDS
    RECORD -->|"owner-wait path: waiting_on_owner,\nnext observation at the same head"| GUARDS
```

- **Unit.** An automation acts at most once per unit: its condition on the item
  at the workstream's recorded head, or at the condition's id when no head is
  recorded. Every outcome except `deferred` and `waiting_on_owner` consumes the
  unit. A run claims its unit before it asks the forge to re-run anything: the
  claim stands as the run's record until the run's own record replaces it, so
  a record that cannot be stored never lets the unit run again at that head.
- **Deferral.** A `deferred` run waits on gates the forge reports. It is
  retried only from a housekeeping sweep, after every match that has not
  acted yet. A deferral or wait that repeats the unit's newest record is not
  recorded again, so repeated observations add no lines; one that changes it
  is, so the newest record of each automation on each condition is what the
  engine last decided.
- **Owner wait.** Before dispatch the engine asks whether the item's owner can
  act on the item's forge, through the same credential decision the action's
  forge call makes: the owner's stored credential (or, in solo mode, the local
  forge login), never another user's or the server's. An owner with no
  credential, or an unassigned workstream, gets a
  `waiting_on_owner` record naming the automation, the owner and the forge's
  login steps (`hashd forge login --host <host>`). A credential gone by the
  time the dispatched run resolves its forge, for its plan or its re-run, gets
  the same wait from the run, which asks the forge nothing. Like the run, the wait
  belongs to the unit, so several occurrences of the condition at one head share
  one record; it is recorded again at that head only when it says something
  new: after a deferral, or for a new owner. The wait is a standing row on the
  workstream (`automation_waiting_on_owner`) while it is at the workstream's
  head, its condition still stands there (any occurrence), no later record of
  its unit exists, no run of its action is open on the workstream (the engine
  dispatches one only once the owner can act; the wait stays in the log), and
  the user it waits on still owns the workstream. An
  automation's `when` may not name `automation_waiting_on_owner`, or any other
  condition the automations engine itself raises: project config validation
  refuses it, since every row the engine raised would be a new condition for
  it to act on, without end. So it clears
  when the condition clears, the head moves, the engine dispatches the run, a
  run consumes the unit or the workstream changes hands; the engine decides again for a new owner at the
  next observation. The first observation that finds the owner able to act
  dispatches once. A credential that cannot be read, or whose check failed
  rather than answered (timed out, the forge not reached, or output that does
  not say the login is absent), is logged as that error and decided again at
  the next observation, never recorded as a wait.

## Story Lifecycle

```mermaid
stateDiagram-v2
    [*] --> queued : hashd plan story / suggestion-backed planning
    queued --> drafting : PM slot acquired; capture input + owner
    queued --> draft_failed : planning failed before acquisition
    queued --> abandoned : hashd cancel
    drafting --> draft : AI generation complete
    drafting --> draft : planner proposes another repository (asks)
    draft --> queued : hashd answer (that question only)
    drafting --> pending : planner identifies unfinished dependencies
    drafting --> draft_failed : AI generation failed
    drafting --> abandoned : hashd cancel (first draft)
    drafting --> draft_failed : hashd cancel (retry)
    pending --> queued : prerequisites satisfied, by completion or a dependency edit
    pending --> approved : hashd approve --force (every prerequisite implemented or abandoned)
    pending --> abandoned : hashd close
    draft_failed --> drafting : hashd story retry
    draft_failed --> editing : hashd story edit
    draft_failed --> abandoned : hashd close
    draft --> editing : hashd story edit
    approved --> editing : hashd story edit (guard - no workstream rows)
    editing --> draft : AI edit complete
    editing --> draft_failed : AI edit refused
    editing --> draft : timeout 15 min
    editing --> draft : hashd cancel (edit of a draft)
    editing --> draft_failed : hashd cancel (edit of a failed draft)
    editing --> approved : hashd cancel (edit of an approved story)
    drafting --> already_done : planner answers already done, reference verified
    editing --> already_done : planner answers already done, reference verified
    already_done --> editing : hashd story edit
    already_done --> abandoned : hashd close
    editing --> already_done : hashd cancel (edit of an already-done story)
    draft --> approved : hashd approve
    approved --> implementing : hashd run (LOCKS story)
    implementing --> implemented : hashd merge (LOCKED)
    implementing --> draft : hashd replan (its workstream held until accepted)
    draft --> abandoned : hashd close
    approved --> abandoned : hashd close
    queued --> closed_by_person : close_by_person (work landed outside hashd)
    drafting --> closed_by_person : close_by_person (work landed outside hashd)
    pending --> closed_by_person : close_by_person (work landed outside hashd)
    draft_failed --> closed_by_person : close_by_person (work landed outside hashd)
    already_done --> closed_by_person : close_by_person (work landed outside hashd)
    draft --> closed_by_person : close_by_person (work landed outside hashd)
    approved --> closed_by_person : close_by_person (work landed outside hashd)
    implementing --> closed_by_person : close_by_person (work landed outside hashd)
    abandoned --> approved : reopen (from implementing or approved)
    abandoned --> draft : reopen (from draft)
    abandoned --> draft_failed : reopen (from draft_failed)
    abandoned --> already_done : reopen (from already_done)
    abandoned --> pending : reopen (from pending)
    abandoned --> queued : reopen (from queued or drafting)
    note right of implementing : hashd cancel stops the workstream's open rebase, run, merge or resolve (refused if nothing in flight; merge past attempt still lands)
```

**Stages:**

| Stage | Description | AI edit |
|-------|-------------|----------|
| `queued` | Planning waiting for the PM slot; ordinary field edits remain available | No |
| `drafting` | AI generating story (in progress) | No |
| `pending` | Story waiting for dependencies before redraft | Yes -- the edit lands back in `pending` (below) |
| `draft_failed` | AI generation failed; needs operator clarification, retry, or close | Yes (via `hashd story edit`; retry with `hashd story retry`) |
| `already_done` | The planner found the work already delivered and hashd verified its reference; waits on a person to close the story with that reference, abandon it, or edit it (below) | Yes (via `hashd story edit`), whether or not it has a workstream |
| `draft` | Generated, awaiting approval | Yes |
| `editing` | AI edit in progress (auto-reverts after 15 min) | No |
| `approved` | Ready for implementation | Yes -- until its workstream row exists (`story_has_no_workstreams` guard, any status including closed/merged; a story owns at most one) |
| `implementing` | Workstream active | No -- `hashd replan` returns it to `draft`, where it is edited |
| `implemented` | Workstream merged | No |
| `abandoned` | Closed without implementation; its requirement stays open in REQS, unless its workstream closed as no-changes-needed (`hashd close --no-changes`), which met it and burns its REQS sections | No |
| `closed_by_person` | Closed by a person because the work landed outside hashd; its requirement is met, so its REQS sections are burned (one `requirement_burned` event), it satisfies a dependent's prerequisite and counts as a finished Arc child, and a merged workstream of it keeps its lineage | No |

**Already done.** A drafting or editing planner may answer that the work was
already delivered, naming a commit SHA, `#<PR number>` or a PR URL
(`prompts/include_planner_already_done.md`). The finalize leg checks it with
the close-with-reference check before any write
(`api.Server.VerifyDeliveredReference`): only a commit reachable from the
target branch or a PR the forge reports merged counts. A commit is read against
origin's target branch as fetched then, the view the planner read, not the
local branch; the close admits that commit on the stored record without
reading it again, and reads any other commit against the local branch without fetching. A pass lands the story
`already_done` (trigger `already_done`, no `failure_cause`), storing the
planner's explanation and the verified reference under `already_done`, which
every story read serves; a first draft's routed target repository, where the
reference was read, is stored with it, and the suggestion stays claimed, through
a later edit too (`reopened_suggestion_claim`). Anything else -- a story
reference, a PR closed without merging, a refused or unverified reference --
lands the ordinary refusal (`draft_failed`, cause `refused`) with the check's
refusal in its reason. An agent edit at Arc proposal review is not checked and
keeps its own refusal landing: the story stays `arc_proposal`. The
exits are `start_edit` (the edit's acquisition removes the record; a cancel
of that edit restores it), `begin_abandon` / `abandon`, and the internal
`close_by_person`; `retry` is deliberately not one. A story abandoned from
`already_done` reopens to `already_done` with its record kept.

An `already_done` story shows the state of each tracker item it is linked to,
in the tracker's own word, or not checked with the reason. It is read live
from the tracker each time the story is viewed (`hashd show` prints it after
the story) and stored nowhere. Nothing depends on it: the story's read, its
`available_actions` and its exits neither wait on it nor change with it.

**Transitions:**

- `hashd approve STORY-xxx` moves draft -> approved. It is refused while
  any blocking clarification on the story is pending, and the story's
  `accept` row in `available_actions` is withheld then with the same reason;
  a pending count that cannot be read withholds it too. A story's own
  approval -- a draft's, or force-accepting a pending story -- whose stored
  size estimate's verdict is `split` or `arc` is refused
  (`approve.size_verdict`), changing nothing, unless the request confirms it
  (`confirm_split=true`; `hashd approve --yes`); so is the generic
  transition's accept edge (`POST /stories/{id}/transition` to `approved`,
  confirmed by the body's `confirm_split`). The refusal names the
  estimate's reason and concerns and an alternative chosen from the verdict
  and Arc membership alone: an Arc (`hashd story arc`) for verdict arc on a
  story in no Arc, otherwise a split (`hashd story split`). That is not the
  story read's size offer: the gate and its help hold even when the split or
  Arc is itself refused and the read offers nothing. The story read serves
  the gate itself as `size_confirmation` (verdict, the alternative it
  recommends, reason, every concern, threshold) for a draft or pending story
  the rule covers, decided by the same rule, so clients never derive it.
  Exempt: an implementing
  story's workstream gate approval, an Arc proposal approval, finishing an approved draft's REQS narrowing, an Arc's own
  approval (an Arc is never implemented itself; its children are, each under
  this rule), and a story with no estimate or verdict `fits`.
  A confirmed approval the rule covers -- accepted, parked for prerequisites,
  force-accepted or accepted through the generic transition -- records one
  `size_verdict_overridden` story event in
  the same write, naming the verdict, the approver and the estimate's reason
  whole; the story read serves the latest as `size_override`, `hashd show`
  prints it, and `hashd log <story>` lists it before and after the story has
  a workstream. `confirm_split` on an approval the rule does not cover
  records nothing, and `POST /events` refuses the type: only the approval's
  write records one.
- `hashd cancel STORY-xxx` abandons a queued story. For a drafting or editing
  story it closes the planner workflow and, when the run holding the story
  closed cancelled (or no run holds it), puts the story back as its entry
  recorded: a first draft is abandoned, a retry returns to draft_failed, an
  edit to the status it started from with that data and the clarifications its
  dispatch superseded. A run that ended another way, or a result that has begun
  to land, stands: cancel changes nothing and names the status the story
  reached. A failed close changes nothing. The story's `cancel` row in
  `available_actions` is offered for these three statuses, and withheld, with
  the route's own reason, for a drafting or editing story entered before the
  entry record existed. For a story whose workstream is rebasing, it cancels the
  rebase. For any other story with a workstream, it checks whether the
  workstream's run (`run:`), merge (`merge:`) or conflict resolution (`resolve:`)
  workflow is open and requests a plain (non-forced) stop through the flow-run
  cancel path: a run closes when its running stage stops; a merge whose merge
  attempt has begun still lands (recording that the cancel came after landing).
  Under a restart hold or an unsettled dispatch the cancel is refused
  unchanged (hold refusal) and nothing is cancelled. When nothing is in flight for the story -- or the
  execution closed before the cancel landed -- cancel refuses with 409
  (`story.cancel.nothing_in_flight`), naming the story's status and next steps.
- `hashd story split STORY-xxx` can create dependent sub-stories in pending
- Initial planning can also declare existing stories in `depends_on`. Hashd
  validates the project-local references and rejects dependency cycles, then
  atomically saves the draft's problem, criteria and dependencies. It enters
  `pending` if any dependency is unfinished, otherwise `draft`. Completion uses
  the same pending-to-queued handoff and replans against the updated codebase;
  it does not approve or run the dependent story. Omitted dependency output
  preserves existing dependencies; an explicit empty list removes them.
  An attempt that found unfinished dependencies defers REQS annotation until
  that replan. If the last dependency completes before its result lands, the
  result still enters `pending` and the recovery scan releases it for
  replan, rather than returning a draft whose anchors were never applied.
- After a non-Arc draft's own `depends_on` validates, the planner runs one
  sequencing turn in the drafting session (`pm_refine_resume`): asked, with
  every other open filed story that does not depend on this story directly or
  transitively listed -- draft, approved, pending or implementing, each with
  its criteria and its plan's micro-commits -- whether the story should wait
  for any of them. The answer only adds
  entries, each with a one-line reason; the combined list is validated
  exactly as a drafted one is. An unreadable or refused answer is fed back
  to the same session in the next sequencing prompt with the complete
  refused proposal or response (including submitted story references and
  reasons when available, without truncation), the specific parse or
  validation failure -- for a cycle returning to this story, naming the
  offending proposed prerequisite and explaining that it already depends
  directly or transitively on this story -- and correction guidance. The
  planner revises only that sequencing answer (removing or fixing offending
  entries, keeping valid ones, or answering `{"depends_on": []}`) while the
  validated draft stands and recorded dependencies remain unchanged; a
  session that cannot carry the turn falls back cold once
  onto the sequencing prompt itself. An added unfinished prerequisite takes
  the deferred path above: the story lands `pending` with no REQS
  annotation, its landing event naming each prerequisite the turn added and
  its reason, and the dependency handoff replans it -- a replan whose own
  drafting turn is sequenced again. The landing combines the drafted list
  with the answer again and validates it again; when that refuses the list
  (a prerequisite the answer added has meanwhile come to depend on this
  story, say), nothing lands, recorded dependencies remain unchanged, and
  the validated draft goes back to the same session with that refusal's
  complete proposal evidence, offending-prerequisite cycle explanation and
  correction guidance, so the planner revises only the answer within the
  same attempts -- or redrafts, when the refused entry is one the draft
  itself names. Arc stories run no sequencing turn.
- dependency completion moves pending -> queued for a fresh plan against current code;
  the plan's own planning-slot acquisition moves it on to drafting
- `hashd approve --force STORY-xxx` (`POST /stories/{id}/approve?force=true`,
  the internal `force_accept` transition) moves pending -> approved, accepting
  the requirements as they stand now, without re-drafting. That is the
  operator's choice, not the automatic path: when the dependencies land on
  their own, the unblock moves pending -> queued and the planner re-drafts
  against the current code. Every listed dependency must be `implemented` or
  abandoned (an abandoned prerequisite counts as nonexistent); a blank,
  unknown, unreadable or not-yet-implemented one refuses it. With dependencies, all implemented, there is no prompt. With none, the
  CLI asks for confirmation (default no) and `-y` skips it; without a TTY and
  without `-y` it refuses rather than accepting.
  The request carries `expected_updated_at`, the `updated_at` of the story
  read the operator reviewed (the CLI's own pre-confirmation read, `-y`
  included); a story changed since is refused with nothing accepted, and the
  operator reloads and reviews it before approving again. Nothing refreshes
  the revision or retries on its own. Only one of this and the unblock can
  take a pending story: the forced write re-checks status, revision,
  clarifications and dependencies in the same transaction as its CAS, and
  records its `story_changed` event there too.

- `hashd story edit STORY-xxx` moves draft -> editing -> draft
- After a non-Arc edit's reply validates -- and only for a story whose edit
  entered from draft, draft_failed, approved or pending, as its entry
  recorded -- the planner runs one sequencing turn in the editing session
  (`pm_edit_resume`, or `pm_criterion_return_resume` for a criterion return),
  exactly as a draft's does: every other open filed
  story that does not depend on this story directly or transitively listed,
  the story's stored `depends_on` as its base, and the same add-only answer
  with a one-line reason per entry, validated as a drafted list is. An
  unreadable or refused answer is fed back to the same session in the next
  sequencing prompt with the complete refused proposal or response
  (including submitted story references and reasons when available, without
  truncation), the specific parse or validation failure -- naming the
  offending proposed prerequisite and explaining that it already depends
  directly or transitively on this story when a cycle returns to it -- and
  correction guidance. The planner revises only that sequencing answer
  (removing or fixing offending entries, keeping valid ones, or answering
  `{"depends_on": []}`) while the validated edit stands, ahead of every
  write, so a failed turn leaves REQS and recorded dependencies untouched. A
  combined list with
  an unfinished prerequisite defers the edit's REQS annotation, as a
  waiting draft's is, so the edit never collides with that prerequisite's
  WIP region. The edit's landing combines the stored list with the answer:
  an unfinished prerequisite lands the edited story `pending`, through the
  same internal `edit_complete` editing-to-pending edge a pending-origin
  edit returns through, its landing event naming each prerequisite the
  turn added and its reason, and the dependency handoff replans it when its
  prerequisites land. Otherwise it lands where it does today. A landing
  that refuses the combined list leaves recorded dependencies unchanged and
  goes back to the same session with the same refused-proposal evidence,
  offending-prerequisite cycle explanation and correction guidance, as a
  draft's does, with the operator's feedback still carried by the edit.
  Agent edits at Arc review run no sequencing turn.
- An AI edit or answer entered from `pending` (`hashd story edit`, a bundle
  `hashd answer`, or the final blocking answer by its own ID) moves
  pending -> editing -> pending: the edited content, new questions and
  unchanged `depends_on` land back in the dependency wait. An edit that fails
  returns the story to `pending` with its prior content, recorded as any edit
  failure is (a `failed` `operation_result`, the feedback kept as a dropped
  edit) with no `failure_cause` and no `draft_failed`: the story did not fail,
  the edit did. A cancel and an editing timeout also return it to `pending`
  with its prior content (a cancel as its entry recorded, writing no failure).
  A timeout is recorded as for an edit from any state: before housekeeping
  revokes the owner it records a `failed` edit `operation_result` and keeps
  the feedback the edit's entry recorded (`claim_origin`) as a `timeout`
  dropped edit, beside the "editing timed out" story change.
  Nothing new releases it afterwards: when the prerequisites are done, the
  dependency release or the stranded-pending recovery sweep moves it to
  `queued`, and the replan proceeds from the content the edit left.
- `hashd run STORY-xxx` moves approved -> implementing (LOCKS story)
- A draft's reads carry the
  `approve_and_start` capability row beside `approve`. It is available when
  the approval would accept the draft now (not park it) and the approved
  story's start offer would pass: `start_impl`'s guards, the assigned
  runner being connected, the team license, and the same ownership decision
  as the approval, which claims the story for its approver. A park, a
  refused approval or a refused start withholds it with that reason; the
  `approve` row stays as it was. A replanned draft keeping an open
  workstream is not offered Go, since its approved run only hands that
  lane back. `start_impl` still requires an approved
  story and there is no combined route: Go sends the ordinary approval, with
  its own confirmations, then reads the story again and sends the ordinary
  story run, through the base-branch choice, only when that read, started
  after the approval committed, is approved and offers `start_impl`. That
  check is the client's, on its own read: `POST /stories/{id}/run` takes no status precondition. The approval stands whenever the run is not sent or is refused. Approve alone stops after the approval, so a PM can hand the
  story off before anything runs.
- `hashd merge <ws>` moves implementing -> implemented
- `hashd close <story>` (`POST /stories/{id}/close`) is one close of three
  kinds, and each says what happens to the story's requirement. Each closes
  the linked workstream too, cancelling a live run first.
  - Plain: the story is abandoned and its requirement stays open -- its WIP
    markers are stripped and its prose stays in REQS -- and a claimed source
    suggestion returns to the backlog. Given a reason (the request's
    `reason`, which needs no workstream), the abandonment stores a closure
    of kind `abandoned` -- who, when and the reason, with no reference -- in
    the `abandon` transition's own write, so a refused or rolled-back close
    leaves none, and its `story_changed` carries the reason; every story
    read serves it whole as `closure`. Given none, it stores no closure.
  - `--no-changes --reason "..."`: no changes were needed, so the requirement
    is met: the workstream closes `closed_no_changes`, the story is abandoned,
    and its REQS sections are burned. The abandonment stores its reason as a
    plain close's does, as a closure of kind `abandoned`.
  - `--ref <ref> --reason "..."`: the work landed outside hashd, so the
    requirement is met: the story closes `closed_by_person`, its REQS sections
    are burned (one `requirement_burned` event, the cleanup's same burn as a
    merge's), its source suggestion stays consumed, and its workstream closes
    `closed` with the reason, its branch always kept. The ref is `#<number>`
    or the PR's URL (a merged or closed PR the forge confirms; an open one is
    refused), a commit SHA reachable from the project's target branch in
    hashd's local repository (resolved to its full SHA, no fetch), or another
    story of the project that is `implemented`; bare digits are refused as
    ambiguous. hashd verifies it before anything changes -- the forge and git
    reads before the project lifecycle lock, the story check under it -- and
    a forge or git failure is answered "could not verify" naming the ref,
    never as a refusal or a confirmation. A ref with `--no-changes`, or
    without a reason, is refused. The story stores the closure -- kind
    `manual`, who, when, the reason and the verified reference -- in the
    transition's own write, and every story read serves it whole as
    `closure`.
  - An open PR: a story whose linked workstream carries a PR hashd has not
    recorded as merged or closed is refused (409 `close.pr_open`, nothing
    changed) unless the close is forced (`--force`, the body's
    `confirm_pr_close`); the story read says so in `pr_close_confirmation`.
    Once a forced close has committed, the PR is closed with a note and its
    pushed branch deleted, kept under `--keep-branch` and for a `--ref`
    close; a PR the forge already reports merged or closed is left as it
    is, with its pushed branch. Under `forge_autocomplete` the PR's
    auto-merge is withdrawn in that cleanup, not before the close. A forge
    that cannot be reached never undoes or refuses the close: it answers a
    warning naming the PR left open, its auto-merge left set or the branch
    left pushed, with the steps to finish by hand.
- `hashd open <story>` (`POST /workstreams/{id}/open`) restores an abandoned
  story with no retained workstream to the lifecycle state mapped from its
  recorded `abandoned_from` (`draft`, `draft_failed`, `pending`, `queued`, or
  `approved`), clears its `abandoned` closure, leaves acceptance criteria,
  plan, decisions, history and the abandonment timeline untouched, and records
  `story_changed` (`"reopened"`). It refuses `abandoning` stories (pointing to
  `hashd close` to finish abandonment), stories closed with `--no-changes`
  (`requirement_met`), Arcs, Arc children whose Arc is terminal or
  `abandoning`, and stories with no recorded `abandoned_from`. A story restored
  to `queued` dispatches planning after commit (recording a refused dispatch
  via `storydeps.RecordDispatchFailure`); a restored `pending` story whose
  prerequisites are already met is released by the stranded-pending
  sweep.
- `hashd close <ws>` unlocks story (returns to approved)
- `hashd story clone STORY-xxx` creates editable copy of locked story

### Tracker stories

A story links to one story in each connected tracker (#2918; see
docs/CONNECTORS.md for which trackers link). A tracker is a connected connector that writes back and resolves
references, with its settings in the project.

- `hashd story link STORY-xxx <ref>` links an existing tracker story, named by
  the tracker's own id (`1234`, or `@azure:1234`). The request checks and
  starts the story's `tracker-link:{project}:{number}` workflow and returns at
  once ("Linking STORY-x to Azure DevOps story 1234. `hashd show STORY-x` shows
  the link, or why it failed."). The workflow reads the tracker story with the
  story owner's account, as planning capture does, validates and captures it
  as a planning reference is, and links it. Its outcome is the story's
  `tracker_link` operation_result: a failure stands on the story as a current
  error, and either outcome emits `story_changed`. Link is withheld while the
  workflow runs. A story that already has a link from that tracker is refused
  ("STORY-x is already linked to Azure DevOps story 12; unlink it first"), and
  so is a story planning or an edit holds.
- `hashd story link STORY-xxx`, with no ref, finds the tracker story tagged
  for the story (`hashd:<project>:<STORY-x>`), else creates it, and links it:
  mechanical, no preview or confirm. The same workflow runs, with a
  find-or-create leg before the link, written with the story owner's own
  account by the rule a connector event follows (no fallback account). The
  created story is one fixed view: the title, a description holding the
  problem, the acceptance criteria and a line naming the hashd story
  ("Created by hashd for STORY-x in project p"). That line links to the
  story's page in the Web UI, `web.public_url` plus
  `/ui/stories/<project>/<story>`, unless `web.public_url` is localhost or a
  loopback address (its default) or the tracker's `link_back` setting is
  `false`. Two or more stories carrying the tag are refused, each named; link
  one by its id. A tracker that cannot create refuses it and points to the
  ref form.
- `hashd story unlink STORY-xxx` (synchronous: the database only) removes
  every link the story has from that tracker, naming each, in hashd only: nothing changes in the tracker, the
  captured inputs stay, and the story's selected references to those items are
  dropped so a later planning run does not link them again.
- `--tracker <name>` names the tracker; it is needed only when more than one is
  connected, and is otherwise refused with the list.

The story read's `connector_links.trackers` carries each tracker's link state
and whether link and unlink are allowed, with the reason when not;
`available_actions` has one plain row for each, `link_tracker_story` and
`unlink_tracker_story`.

**Outstanding tracker notes.** Every unresolved failed or unconfirmed note from
every grouped `story_note` `operation_result` (including previously recorded
rows) is exposed on `GET /stories/{id}` (and `GET /stories/{ref}/show`) in
`outstanding_notes` with a stable individual identity (`<event_id>:<note_index>`),
destination (`connector`, `connection_id`, `resource_id`, `item_ref`), complete
body, failure reason, and `unconfirmed` flag. `available_actions` carries
`dismiss_story_notes`, available to an authorized writer whenever at least one
outstanding note exists (withheld while the story is `abandoning`, when none
remain, or when ownership refuses changes). `hashd story note dismiss <story>
[--item <ref>]` calls synchronous `POST /stories/{id}/notes/dismiss`, accepting
mutually exclusive `note_id` (one exact note) or `item` (every matching note on
that item, never widening an unmatched selector), or neither (all outstanding
notes). Dismissal records exact resolved identities in a `story_note` `retired`
`operation_result` row without modifying original history, affecting siblings,
unrelated failures, or later occurrences, and performs no external tracker
write.

`available_actions` also carries `retry_story_notes` under the same refusals,
withheld as well while a retry for the story is running; the run's close is
announced with one live `story_changed` frame and no `events` row, so clients
re-read the row it brings back. Only an explicit
`hashd story note retry <story> [--item <ref>]` or
`POST /stories/{id}/notes/retry` retries notes (the same `note_id` / `item` /
neither selectors and refusals as dismiss). `item` matches a bare item ID across connectors, or `@<connector>:<id>` on that connector only, and every matching note on it; an empty one is refused rather than widened. Retry differs from Dismiss in that it writes to the tracker when a check
confirms the note is absent; Dismiss only clears notes in hashd. The route
returns `retry_ids`, the exact identities dispatched, and runs asynchronously
as the story's
`storynote-retry:{project}:{number}` workflow, one at a time per story. Each
selected note is revalidated as still outstanding (a note resolved meanwhile
is never resent), then checked read-only at its original destination with its
original author's account: a note already on the tracker is resolved without a
write, only a check confirming absence permits the one write of the original
text, and an inconclusive check, a failed write or an unknown outcome keeps the
note outstanding under its original identity with its current reason. The
retry records one `story_note` `operation_result` resolving exactly the
identities it settled; original history and unrelated failures stay, and the
story's note alert clears only when no outstanding note remains. Nothing is
retried automatically.

### Changing an implementing story's requirements

What happens to REQS at each stage of a story is in [docs/REQS.md](docs/REQS.md#a-storys-claim-stage-by-stage).

Until its workstream's first breakdown starts (the run's `breakdown` substage
stamp, in this run or any earlier one), an implementing story takes the
criteria verbs and field edits as an approved story does: the breakdown reads
the edited criteria, and a plan provisioning already seeded has its
story-derived head rewritten from the edit, its micro-commits kept.

From that stamp on, its requirements change only in planning: `hashd replan
STORY-xxx` returns the story to `draft` with its workstream held, where `hashd story
edit`, the criteria verbs and `hashd approve` work as they do on any draft.
On the implementing story itself, the criteria verbs are then refused
(`story.content_locked`) naming `hashd replan
STORY-xxx --from-commit <commit in progress>`, which keeps every landed
micro-commit, or the full replan when the workstream has none undone.
`hashd story edit` (the agent edit) is refused on an implementing story
throughout (`edit.state_ineligible`), with the full replan as its next step.

### Content ownership and recovery

Ordinary field/criteria mutations check eligibility, read the current story and save in one database transaction. Compatible updates preserve both changes. Lifecycle changes and their metadata use the same boundary; a retry or recovery derived from an earlier read refuses if that input changed. `pending` and `abandoned` retain their ordinary-field eligibility; the table above describes AI edits.

Planning dispatch captures `drafting_started` (initially `created_at`).
Delayed begin and timeout handling must match that handoff; they cannot adopt
a later retry before its activity acquires ownership. On entering
`drafting`/`editing`, planning/edit acquires the input snapshot and durable
`content_owner` together. The owner is the initiating Temporal execution
RunID, independent of story/workstream identity.

The write that moves a story into `drafting` or `editing` also records its
pre-entry state under `claim_origin`: the status and data it had just before
it entered, without the claim stamps. `reqs.AcquireStoryContent` writes it when
a claim moves the story, and the retry route writes it when `retry` moves a
`draft_failed` story to `drafting` (the planner then re-acquires without
moving it). Every exit from `drafting` or `editing` removes it. Operator cancel
restores from this record and nothing else; a story that entered before the
record existed has nothing to restore and cannot be cancelled.

Queued edits reload content when acquiring ownership, not when joining the PM
queue. Planning routes and refines from that acquired title and story, preserving
accepted queued edits and criterion IDs rather than replacing them with stale
dispatch inputs.

Results require the same owner and stage; returning to the same stage under a
new operation does not authorize an old result. Success atomically commits
content, new questions and `draft`; failure commits its cause and
`draft_failed`. An edit entered from `pending` lands in `pending` instead, and
its failure returns it there with no cause. Suggestion completion/release separately checks the linked
story, expected lifecycle and planning handoff in its transaction, so a late
result cannot release another story's or retry's claim.

The FSM revokes result permission when leaving the owned stage. Before applying
REQS, the planner checks ownership under the file lock and records
`content_applying` (the lock directory). The FSM refuses exit while that lock
is held; its CAS also detects content/ownership changes or a write interval
starting after the lifecycle read. Git children inherit the lock, so worker
death does not release surviving writers. Completion and recovery clear the
marker only after reacquiring the lock. Success completion waits for those
inherited-lock holders before its transaction, with plain reads and up to the
`requirements_lock_wait` bound (see Deadline inventory): a nonblocking look that
finds the lock free clears only its own owner's marker under the reacquired
lock, and the same output then lands. The first look that finds the lock held
records the wait once as a story-scoped `blocked` `operation_result`, which
reaches the live stream and the events feed only: story reads drop notices. If
its stage or owner changed meanwhile it applies no result content and releases
nothing; an edit's operator feedback is still kept as a dropped edit. If the
lock is still held when the bound ends, the story keeps its owner and marker
and records a diagnostic that the project-wide REQS lock is still held. A
lock that cannot be checked ends the wait at once: the story keeps its owner
and marker and records the lock's acquire error. Four records say the story
keeps its owner: the lock-held record at the end of the wait, the
unchecked-lock record, a stopped result's record, and the lost-result
fallback's refusal record below. Each is written in the transaction that finds
the execution still owning the story in stage, and published after it commits.
No database transaction spans Git.

| Path | Ownership lifetime and release |
|------|--------------------------------|
| Normal result / agent refusal / failure | The current execution finalizes atomically, then releases; an old execution cannot release a newer owner or replace its content. A success first waits, outside any transaction and up to the `requirements_lock_wait` bound, for Git descendants still holding its inherited REQS lock, clearing only its own marker under the reacquired lock; if the lock is still held at the bound it keeps ownership and the marker and records the lock-held diagnostic, with edit feedback kept as a dropped edit. A lock that cannot be checked ends the wait at once: ownership, the marker and edit feedback are kept the same way, and the story records the lock's own error as the cause, with no next step. |
| Cancellation / worker death | Ownership lasts until failure finalization or recovery. A cancellation request alone does not prove activities stopped. A success finalization cancelled before its result lands records on the story, on a context detached from the cancellation and in the same transaction that finds it still owning the story in stage, the lock-held diagnostic when its most recent look found the REQS lock held and otherwise that it was stopped; the story keeps its owner and any requirements-write marker still set. One stopped by its activity deadline records no `operation_result` (an edit still keeps its feedback as a dropped edit, which the fallback's replaces): Temporal discards that leg's outcome and reports a timeout, so the lost-result fallback below records it. A look that finds the lock cannot be checked records the same way: on a context detached from a cancellation that coincides with it, and not once the deadline has expired. Delivery is not exactly once: a record that commits before the leg's response is lost -- its deadline expiring or its worker dying before the body returns -- is followed by the fallback's own. A success leg that ends without recording an outcome -- its worker lost, failing before its body ran, or its body returning an error it did not record -- is failed with that reason only while its execution still owns the story, because a leg declared lost can still land; an edit's feedback is saved with it. While the project-wide REQS lock is held the guard refuses that failure: the story keeps its owner and marker, an edit's feedback is still saved, and the story records the lock-held diagnostic instead. If the lock cannot be checked the guard refuses the same way, and the story records the lost result with the guard's refusal as its cause and no next step, since timeout recovery is refused until the lock can be checked. |
| Operator cancel (`hashd cancel`) | `POST /stories/{id}/cancel` closes the story's `plan:` or `edit:` run and confirms it closed, then restores the story only when the run holding it closed Canceled, or no run holds it. Cancel wins only until the flow begins to finalize: the execution's REQS write interval stamped, or a finalize leg scheduled; a validated result that has done neither is discarded. Before that the flow waits for its cancelled activities and writes nothing -- no `draft_failed`, failure cause or dropped edit -- and `reqs.CancelStoryContent` restores the story in one write that also revokes the owner: a first draft (entered from `queued`) ends `abandoned`, a retry returns to `draft_failed`, and an edit returns to the status it started from with the recorded data, its dispatch's superseded clarifications back to `pending`. After that point the finalize leg runs to its end, including its dropped-edit writes on ownership loss; cancel changes nothing and reports the status the story reached. A failed or unconfirmed close changes nothing. For a story whose workstream is rebasing, it cancels the rebase. For any other story with a workstream, it checks whether the workstream's `run:`, `merge:` or `resolve:` workflow is open and requests a plain stop through `cancelFlowRun` (unsettled-dispatch check, `admitCancel` -- which refuses under a restart hold -- and archive-cancellation record): a run closes when its running stage stops, and a merge whose merge attempt has begun still lands. When nothing is in flight (or the workflow closes before the cancel lands), the route refuses with 409 (`story.cancel.nothing_in_flight`). |
| Editing timeout | Housekeeping rechecks the 15-minute clock inside the mutation, refuses an active/unverifiable REQS write, otherwise returns to `draft` (to `pending` for an edit entered from `pending`) and revokes the owner. For an edit from any state it records, in the same write and before the owner goes, a `failed` edit `operation_result` and the feedback the edit's entry recorded (`claim_origin`) as a `timeout` dropped edit, beside the "editing timed out" story change. Scheduled housekeeping itself waits for the PM section. |
| Planning timeout / dispatch compensation | Recovery checks its inspected row again. An unavailable liveness probe retains the story; with no configured client, recovery may revoke database writes without claiming workflow closure. A parent timing out before its first acquisition may fail `queued`; retries enter `drafting`. |
| Story-to-workstream claim | Routing must still match the story at the atomic `implementing`/`provisioning` claim. Orphan cleanup follows that claim, outside the transaction; failure uses `provision_error`. |
| Deferred split / AC amendment | These proposals do not own story content while awaiting a human. Apply validates the saved source anchor and current eligibility inside the mutation; stale proposals preserve the story and saved answers. |

Independently saved answers and ruling IDs retain their current clarification/round semantics. An edit dispatch stamps each clarification it supersedes with the edit execution's run ID, so a cancel of that execution returns exactly those rows to `pending`; rows answered or superseded by anything else stay as they are. The edit request reads the pending rows, dispatches and supersedes them under the project lifecycle lock, and the cancel restores under it, so the stamp always lands before that cancel's restore and before a competing edit reads the rows. Unapplied edit feedback is preserved even when a surviving REQS writer prevents failure finalization; a successful edit retires the dropped-feedback records present in its captured input and any record of the feedback it applied, without relying on timestamp ordering. The story/workstream association is checked together for amendments; unrelated workstream activity does not acquire story-content ownership. The PM singleton and REQS/SPEC artifact locks retain their separate responsibilities. Transactions protect short persistence boundaries; no database transaction spans a planner call. Agent ownership is durable precisely because a transaction cannot safely cover that wait.

### Dependency handoff (pending -> queued)

`hashd story split` can give a sub-story a `depends_on` list, and a story with one starts in `pending`. That state has five edges — `unblock`, `abandon`, `start_edit` (to `editing`, behind `hashd story edit` and `hashd answer`; see the lifecycle above), the internal `force_accept` behind `hashd approve --force` and the internal `close_by_person` (see Transitions above) — and no operator command drives the first. What drives it is a dependency completing.

When a story reaches `implemented` — by merge finalization, by the externally-merged-PR archive that runs the same finalization, or through the story-transition route — the server walks that story's `pending` children and releases every one whose dependencies are now **all** `implemented` or abandoned; an abandoned prerequisite counts as nonexistent for story prerequisites. Anything less holds the child: a dependency still drafting or approved, or one missing from the project entirely. A `depends_on` entry links its prerequisite by the story's number within the project, so a retype or an alias never changes which story it names; an entry that named no story when the links were migrated keeps its recorded text, names no record, and holds the child like a missing one. A completion only considers the children that link it, so one merge never sweeps the project.

A released child follows `pending -> queued` and waits there for the
project's planning slot, so dependents released together read `queued` while
one planner runs. Its replan's slot acquisition moves it to `drafting`; it
plans against current code, then waits at `draft` for a human. The handoff
stamps `drafting_started`, its queue entry and renewed handoff identity, so
stale-draft recovery measures its wait from release rather than the parent's
breakdown time; its drafting age runs from the slot acquisition. Before
failing an overdue draft, the sweep probes its planning workflow;
a split child still queued behind `pm` is spared. Probe errors fail alive.
With no configured client, checked recovery revokes result permission instead
of claiming execution stopped. One probe budget covers the whole pass, preventing
per-story waits on an unresponsive sidecar.

The `hashd restart` in-flight board uses the same verdict, not age alone.
A spared `queued`/`drafting` story also retains its suggestion claim,
preventing the same pass from calling its plan both live and orphaned. Other
stale claims—on `draft`, `approved`, `implementing`, or missing
stories—are released by `planning_started` alone.

Three passes re-run the identical walk for children a completion path missed: `hashd plan reset` (the planning reconcile), the per-project housekeeping sweep, and the reconcile hashd runs at restart. They key on dependency state rather than on a parent id, so they need no record of which completion skipped the handoff. Each reports the children it released, meaning they left `pending` and their replan was dispatched — only the first child's dispatch is inline, so a later failure lands on the story rather than in that count.

```mermaid
stateDiagram-v2
    pending --> queued : prerequisites satisfied (unblock)
    queued --> drafting : planning slot acquired (start_drafting)
    queued --> draft_failed : replan proven refused (draft_fail)
    drafting --> draft : replan complete -- awaits a human
    drafting --> draft_failed : replan proven refused (draft_fail)
    draft_failed --> drafting : hashd story retry
```

**Refused or unconfirmed dependency replans.** A proven dispatch refusal moves
the child to `draft_failed`, retaining its own error and retry, edit and close
actions. It does not block planning other stories through `/plan/new`,
`/plan/quick` or `/plan/claim`.

**Planning from an existing PR.** `pr_ref` on quick planning, on a suggestion claim or on a story edit asks for a PR; `selected_pr` is one the server has confirmed. Quick planning and a claim save the request before dispatch, in the transaction that creates the story; an edit saves nothing until it settles. The dispatched planning workflow confirms it with the story owner's credentials: open, in the story's repository, source branch live on origin, and no existing workstream for it in that repository. Refused, planning fails with that reason and keeps the request for retry. Confirmed, the repository, number, URL and branches are fixed: retries, clarifications, edits, prerequisite waits and approval keep them, a retry refuses changed branches, and no routing or planner advice can redirect them. A request may carry the repository it expects. The server checks it inside the claim's transaction, or for an edit under the project lifecycle lock; a mismatch is refused before anything is written, and it never chooses the repository.

**Claiming a suggestion with a PR.** One transaction files the story, its provenance and the request, and takes the suggestion. Dispatch follows the commit.

- Refused before filing: nothing is written.
- Dispatch refused: `RevertClaimedSuggestionStory` removes the placeholder story and frees the suggestion.
- Confirmation refused after dispatch: the claim stands, and the story uses ordinary planning retry.

**Adopting a PR on an existing story.** The server permits it (`adopt_pr`) on a `draft` or `pending` story that is no Arc and has never had a workstream, a removed one included. The story enters `editing` through the ordinary `start_edit`. Feedback edits, answers, replan and reset cannot introduce a PR. Admission takes the project lifecycle lock that Run takes, so one of the two wins and the other is refused. It binds the proposal to the repository's registration, checkout path and origin. Preparation, the REQS write and settlement each check that binding again and refuse if the repository was deleted, re-registered, moved or repointed. The REQS write holds the lifecycle lock, and all three refuse when the lock is taken, so a cancel can join them. Settlement checks once more for a workstream, then writes the confirmed PR and the revised content in one transaction and publishes after the commit. Any other end (failure, cancel, failed dispatch, stale-edit recovery) keeps the previous plan and selection. A story that came from `pending` returns to its prerequisite wait, and its release replans from the new content.

Adopted-story initial planning and subsequent refinement receive the complete existing changes relative to the confirmed PR target branch, even when it differs from the repository default. Server preparation reads the selected PR as the story owner and recovers every omitted diff section with complete per-file forge reads. It discards the first diff to establish both comparison revisions before collecting evidence, then verifies the confirmed target identity and both revisions through a final metadata read. A source push, retarget or target-side comparison revision change during collection refuses planning. The comparison is supplemental starting-state evidence, separate from operator instructions: original requirements and operator decisions remain authoritative, satisfied work is distinguished from outstanding work, and unrelated PR changes imply no new requirements. Retry, interrupted-session resume and cold fallback carry the same complete evidence. An unreadable comparison, inconsistent per-file read, prompt override that omits or alters evidence, or runner input exceeding its hard transfer bound stops the affected stage explicitly through existing planning failure reporting; no partial comparison reaches the planner.

**Adopted PR Run admission and handoff.** Before the first workstream claim, Run rechecks the confirmed repository and canonical PR identity, both branches, open state, same-repository source ownership and the source branch advertised live by origin. The check runs through a dispatched Temporal workflow using the story owner's credentials, outside the claim transaction; its progress and full refusal are durable story events. A changed or ineligible selection creates no workstream and substitutes no branch. The confirmed PR target leads `default_base_branch` and Run's presentation; a conflicting explicit base is refused, regardless of delivery choices or repository defaults.

The serialized claim rechecks exclusive association by repository and PR number, including retained closed associations. Source branches also remain exclusive within the repository, even across different PR numbers. Equal numbers and branch names in different repositories are independent. It records the PR source as `branch`, target as `base_branch`, and `pr_number` and `pr_url` together with the story link and implementing transition, or rolls everything back. This committed row is the durable handoff to the existing run dispatch. Provisioning and execution of a PR-bearing workstream belong to the separate execution story; ordinary stories and existing workstream execution keep their behavior.

A dispatch error alone is not proof: Temporal may already have accepted the
start. The server fails the child only when a workflow probe confirms nothing
is running. Otherwise it leaves the child `queued`, records the unconfirmed
outcome and relies on the stale-draft sweep.

Every path dispatches its first child inline. A refusal stops that walk: one
child becomes `draft_failed`, and the remaining eligible children stay
`pending`. Thus `hashd plan reset` against six stranded children and a
sidecar refusing starts reports one failure and five retained children. API
paths background subsequent dispatches; if refusals begin after the first
start, each affected child becomes `draft_failed` with its own recorded
refusal. Pending-child recovery cannot reclaim those failed drafts; each needs
`hashd story retry`.

The walk and failure-record writes have separate bounds: see
`dependency_handoff` and `dispatch_failure_record` in the
[Deadline inventory](#deadline-inventory). Against an unresponsive sidecar:

- Merge finalization dispatches every child inline under one
  `dependency_handoff` budget. Unreached children remain `pending` for the
  reconciliation passes above.
- The API backgrounds all but the first dispatch, with no aggregate budget.
  Those children reach `queued` with unconfirmed-dispatch records and are
  recovered by the stale-draft sweep.

These different bounds leave different resting states; both have recovery paths.

### Arc proposal (draft/approved -> arc_proposal -> origin or approved)

An Arc proposal operation plans a story's breakdown into an Arc's children and is the only way a story becomes an Arc. The story keeps its identity and type until an approval converts it. Approval relabels the story by its new type: its served `story_label` reads ARC- with the same number, while its stored `id`, number and links stay the same. While a completed proposal awaits review its requirements stay editable through their existing writers, and an edit makes that proposal stale without changing it.

```mermaid
stateDiagram-v2
    draft --> arc_proposal : request_arc_proposal
    approved --> arc_proposal : request_arc_proposal
    state arc_proposal {
        [*] --> queued : request write
        queued --> planning : pm slot acquired
        planning --> proposal_ready : proposal stored
        queued --> failed : failure recorded
        planning --> failed : failure recorded
        queued --> cancelled : cancel (discard=false)
        planning --> cancelled : cancel (discard=false)
        failed --> cancelled : cancel (discard=false)
        proposal_ready --> discarded : discard (discard=true)
        proposal_ready --> applying : approve (by state)
        proposal_ready --> editing : agent edit of the source entered
        editing --> proposal_ready : agent edit ended (failure recorded)
        applying --> approved : application written
        applying --> proposal_ready : refused before REQS
        applying --> applying : refused after REQS / retries exhausted
    }
    arc_proposal --> draft : cancel_arc_proposal / discard_arc_proposal (origin draft)
    arc_proposal --> approved : cancel_arc_proposal / discard_arc_proposal (origin approved)
    arc_proposal --> approved : approve_arc_proposal
```

- **Operations, attempts and stored proposals.** An operation groups attempts,
  and each attempt has its own `arc_proposals` row and its own execution. The
  request writes the operation's `initial` attempt; a `revision` attempt
  plans against a stored target proposal row (`target_proposal_id`), and a
  `retry` attempt names the attempt it retries (a retry or resume of a
  revision copies its chain root's `target_proposal_id`). Every row carries
  `operation_id`, the execution of the operation's initial attempt. A row
  names its story by the story's number within its project, and a decision's
  `child_story_ids` names each child by number, so a retype or an alias never
  detaches an attempt or a child; every read serves the stored ids. The
  operation's `guidance` is its initial guidance only; revision guidance is
  stored whole per revision attempt, bound to its target proposal row, the
  source revision it was planned from, the principal that requested it and
  the time. Each stored proposal is written on the attempt that produced it,
  so the operation's rows are its proposal and guidance history.
- **Current attempt, review target and effective phase.** One rule
  (`reqs.ResolveArcProposalOperation`) reads a story's latest operation, the
  operation of its highest-id row, and every read of its proposal state uses
  it: the fences, cancel, decision resolution, the source-edit admissions,
  the way-out rows and the story and list reads. The *current attempt* is the
  operation's highest-id row. The *review target* is its highest-id completed
  proposal row (`proposal_ready`, `editing`, `applying`, `approved`,
  `discarded`), or none. The *effective phase*, and the row that
  carries it, is the current attempt's while that attempt is `queued`,
  `planning` or `failed`, or is itself the review target; the review target's
  when a later revision or retry attempt is `cancelled`; and the current
  attempt's otherwise. Phase, stale and runtime are served off the effective
  row. Decisions (approve, discard and revise) act on the story's current
  review target resolved inside `reqs.WithStory` with no caller-supplied
  proposal id or source revision; while an attempt is `queued`,
  `planning` or `failed` no approval or revision is offered or taken (only a
  stranded revision chain's target may be discarded). Source edits are
  unbound the same way: the request carries only the story id, and the
  server admits it against the story's current state
  (`reqs.EnterArcProposalSourceEdit` on the current operation), with no
  caller-supplied proposal id or source revision.
- **Phases**, on the attempt's `arc_proposals` row and displayed like a
  runner substage (`arc_proposal / <runtime> (<phase>)`): `queued`,
  `planning`, `proposal_ready`, `failed`, `cancelled`, `discarded`,
  `applying`, `approved`, `editing`, `needs_input`.
- **Ownership lifetimes.** The `pm:{project}` planning slot is a separate
  scheduler: generation holds it only while the plan step runs, and nothing
  holds it during review. Exclusive story content ownership (`content_owner`
  naming the operation's execution) is held only while the operation's work
  runs or waits on its exit: `queued`, `planning`, an unresolved `failed`
  attempt, an attempt parked in `needs_input` on its question round, and
  `applying`.
  An agent edit of the source at review (`editing`) is held by the edit's own
  execution, never the operation's: from its acquire in the `pm:{project}`
  slot until its result, its failure or the editing timeout returns the
  operation to `proposal_ready` in the same write that releases it.
  The request write sets it, together with the move to `arc_proposal` and the
  queued row. The store releases it in the same guarded write that records
  `proposal_ready`, so a ready proposal has no exclusive holder; its
  execution stays on the row as provenance and grants no write authority. The
  approval's `applying` write takes it again, refusing a story that has any
  owner; a refusal before REQS releases it with the return to
  `proposal_ready`; the cancel writes clear it as they return the story to
  its recorded origin, and the application write as it accepts the story. One rule (`arcProposalHeld`, read by the
  operation's fence) states this per phase, for every attempt kind: every
  write in between -- planning, the stored proposal, a failure, a decision --
  is admitted only for that execution while its attempt is the effective row
  of the story's latest operation and the story is held as its phase
  requires; a refused write writes nothing. An unfinished revision or retry
  attempt (`queued`, `planning`, `failed` or `needs_input`) holds
  `content_owner` under its own execution through the same fence, never the
  target version's, and its store releases it as the initial attempt's does;
  there is no second lock. While an attempt waits in `needs_input` its story's
  source is not edited; the answers completing its round resume it, and the
  whole-operation cancel of an initial chain, the revision cancel and the
  discard of a revision chain's target are its other exits, each
  cancelling the round's pending questions in the same write.
- **Workflow:** `arcproposal:{project}:{number}`, queued in the
  `pm:{project}` planning slot as section kind `arc_proposal`. Inside the slot
  it moves queued -> planning, runs the plan_split stage in Arc mode against
  the source as it stood at the request (`ArcProposalSourceRevision`), and
  stores the keyed proposal. An agent failure, timeout, invalid proposal or
  changed source records `failed` with the whole Diagnostic, the cancel step
  out of `failed` (not for a revision or retry attempt over a stored target,
  whose cancel ends only that attempt), and the plan_split transcript location
  when the agent ran.
  A planner that asks for a missing product fact instead -- a validated
  result carrying `questions`, from any attempt kind, Arc mode only -- parks
  the attempt in `needs_input` under the same fence and unchanged-source
  check, in one write: `content_owner` kept, the questions stored as one round
  of blocking clarifications bound to the operation and the asking attempt,
  and anything returned alongside kept whole on the row as evidence -- its
  `needs_input` phase keeps it evidence, never a stored proposal, the review
  target or approvable (`reqs.ArcProposalCompleted`). The
  run then ends without the Autonomous policy and releases the slot.
  An operation cancelled or superseded meanwhile is refused by its fence, before
  the agent runs or at the write, and writes nothing. Cancelled while queued, it
  writes nothing; the cancel owns that write.
  A revision attempt, and a retry whose chain of retry references starts at
  one, runs the same workflow, slot and stage: planning reads what it plans
  from out of the operation's stored rows, whole, never the workflow input's
  copy -- the target row's stored proposal with its keys, this revision's
  guidance, the initial guidance, and every earlier revision record in order
  with its target proposal row and status (`active`, `consumed` once a proposal
  was stored from it, `cancelled`). A retry whose chain starts at the initial
  attempt plans as an initial attempt. The result keeps every carried key,
  gives each new child the next key no child of the operation's history has
  used, records each child's `derived_from`, and is stored only under the
  attempt's own execution, in phase `planning`, with the source revision
  unchanged: on the attempt's own row, which becomes the review target and
  supersedes the target proposal, back at `proposal_ready` with
  `content_owner` released in the same write. The target proposal's row is not
  written, and the Autonomous policy then runs as for an initial proposal. A
  key or derivation the store cannot resolve is invalid output; like every
  other revision failure it records the attempt `failed` with its guidance kept
  and the target unchanged.
- **Entry:** `POST /stories/{id}/arc-proposal` (body: `guidance`), offered by
  the `request_arc_proposal` row of a draft or approved story's
  `available_actions` (withheld by the Arc eligibility rule and the edge's
  guards). `hashd story arc <ID>` posts `POST /stories/{id}/arc-proposal`, the CLI form of `request_arc_proposal`.
  Pending blocking story content questions (kind `question`, with missing urgency
  treated as blocking) withhold this action, approval/acceptance, split,
  implementation start and ready Arc-plan approval. The refusal names the
  questions and `hashd answer <story>` with the project. The computed Arc
  recommendation still shows; the split's `breakdown_proposal` is not a content
  question.
  The request refuses before writing while the story's `arcproposal` workflow
  is still open or the probe cannot answer, then writes the reservation and
  dispatches. A start Temporal refused, or never attempted, records `failed`
  with the response's Diagnostic; an AlreadyStarted start is reconciled when
  the open run's memo names this execution and fails naming the other one
  otherwise; a start that ended without an answer leaves the operation
  `queued`.
- **Exits**: cancel (`discard=false` or omitted) and discard (`discard=true`)
  through `POST /stories/{id}/arc-proposal/cancel`, back to the origin (`draft`
  or `approved`); approval through `POST /stories/{id}/approve` when the story
  is in `arc_proposal` (or when an approved Arc's latest Arc operation still
  owes its REQS scope write), and the Autonomous policy's approval of a
  proposal just stored, through the same Arc decision service, to `approved`
  whatever the origin. The help recorded on a failed attempt names that
  attempt's exits with their routes -- a revision chain's retry, revision
  cancel and target discard, an initial chain's cancel and retry -- as advice;
  clients act from `available_actions`.

  **Answers and resume.** An attempt in `needs_input` takes its round's
  answers on either answer route, offered as the **Answer questions** row
  (`resume_arc_proposal`) only while it waits. Answers are input, never
  control flow: each is saved as typed to its question, so "approve" or
  "discard" decides nothing, and no answer ever starts a story edit. Answers
  that leave the round partly pending resume nothing and the response names
  each unanswered question. The answer that completes the round is admitted
  as every new attempt is (restart hold, open workflow, config), saves its
  answers and inserts a queued `resume` attempt of the same operation in one
  write, taking the story over from the asking attempt, and then dispatches
  it. The resume plans with the operation's answered rounds, as its chain
  (guidance, target, origin); a failed resume, its dispatch included, keeps
  the answers and is retried, never answered again. A repeat after the
  resume, or a late answer to a cancelled question, is refused stale (409)
  naming what won.

  ```mermaid
  stateDiagram-v2
      state "proposal_ready" as ready
      state "applying" as applying
      state "discarded (story at origin)" as discarded
      state "approved (Arc approved, children created)" as approved
      state "queued (revision attempt, target stays stored)" as queued
      state "failed (revision attempt, target stays stored)" as failedrev
      state "needs_input (attempt waits on its question round)" as needsinput
      state "queued (resume attempt)" as resumed
      state "cancelled (story at origin)" as cancelled
      ready --> discarded : cancel route + discard=true (discard_arc_proposal)
      ready --> queued : arc-proposal route in arc_proposal + guidance (revise_arc_proposal)
      queued --> failedrev : revision planning or dispatch failed
      queued --> ready : cancel route, discard=false (cancel_arc_revision)
      failedrev --> ready : cancel route, discard=false (cancel_arc_revision)
      failedrev --> queued : retry route + arc_attempt (retry_arc_proposal)
      failedrev --> discarded : cancel route + discard=true (discard_arc_proposal)
      queued --> needsinput : planner asks for a missing product fact (questions bound to the attempt)
      needsinput --> needsinput : answer route, round still partly pending (answers saved, nothing resumed)
      needsinput --> resumed : answer completing the round, either answer route (resume_arc_proposal)
      resumed --> ready : resume planning stores a proposal
      needsinput --> ready : cancel route, discard=false, revision chain (cancel_arc_revision)
      needsinput --> discarded : cancel route + discard=true (discard_arc_proposal)
      needsinput --> cancelled : cancel route, discard=false, initial chain (cancel_arc_proposal)
      ready --> applying : approve route in arc_proposal (arcdecision run dispatched)
      ready --> applying : Autonomous policy, autonomous at decision time (same service, decider autonomous_policy)
      applying --> approved : application written (approve_arc_proposal)
      applying --> ready : refused before REQS, or a fresh start refused
      applying --> applying : approve route in arc_proposal, run confirmed closed (re-dispatch)
  ```

  **Decision resolution rule.** Approve, discard and revise act on the story's
  current proposal with no caller-supplied proposal version or source revision:
  the server resolves `op.Target` of `reqs.ResolveArcProposalOperation` inside
  `reqs.WithStory` (`reqs.ResolveArcProposalBinding`). Route selection is by
  story state or explicit verb selector:
  - `POST /stories/{id}/approve`: takes the Arc branch when the resolved story
    is in `arc_proposal` (without `force`, which stays on the ordinary branch
    and is refused by `arcProposalRefused`), and also when the story is
    `approved` and its latest Arc operation is `approved` with its REQS scope
    write still owed (`arcDecisionOwedScope`).
  - `POST /stories/{id}/arc-proposal/cancel`: takes the `discard` boolean query
    parameter (default `false`). `discard=true` discards the current proposal
    (and cancels any stranded revision attempt over it); `discard=false` or
    omitted cancels the operation or revision attempt.
  - `POST /stories/{id}/arc-proposal`: when the story is in `arc_proposal`,
    revises or refreshes the current proposal (non-empty `guidance` required,
    400 `story.arc_proposal.revise` otherwise); otherwise requests a new Arc
    proposal.

  Every decision is admitted under `arcProposalFence` for its action's phases
  (a ready proposal has no exclusive holder; an `applying` one is held by its
  execution; a discard also admits a ready target behind a stranded revision
  chain in `failed` or `needs_input`) and replays when the latest operation's
  target already recorded that decision. There is no source-revision freshness
  refusal at approval or at application (`AdmitArcProposalApplication` keeps
  only `arcProposalFence` at `applying`), while planner result store paths
  (`StoreArcProposal`, `AskArcProposal`, `PrepareArcProposalInput`) keep their
  unchanged ownership checks comparing the attempt's recorded `source_revision`
  against `db.ArcProposalSourceRevision`. When no decidable proposal exists,
  the resolver refuses (409, `story.arc_proposal.stale`) naming what became of
  the operation, the current attempt when it is another, and the story's status
  once it has left `arc_proposal`, and changes nothing. No clarification decides
  a proposal: the operation creates none, and an answer of "yes" or "no"
  reaches neither the breakdown answer nor the Autonomous breakdown acceptance
  for a held story.

  - **Cancel** (`discard=false` or omitted): `cancel_arc_proposal` from
    `queued`, `planning`, `failed` or `needs_input`. The cancel write lands
    first, then the workflow is asked to cancel; a failed ask is reported,
    never undone. A cancel landing between a request's reservation and its
    start finds no run; the request re-reads the operation after starting and
    cancels the run it started. A revision chain over a stored review target is
    cancelled alone (**Cancel revision**). At `proposal_ready` it is refused
    (409, `story.arc_proposal.ready`), naming discard, and so at `editing`,
    naming the running agent edit; at `applying` it is refused (409,
    `story.arc_proposal.applying`), since the application may already have
    reached REQS. The CLI form is `hashd story arc cancel <ID>`, which sends no
    `discard` selector.
  - **Cancel revision** (the cancel route with `discard=false` or omitted,
    `cancel_arc_revision`): while a revision chain -- a revision attempt, or a
    retry or resume whose chain starts at one -- is `queued`, `planning`,
    `failed` or `needs_input`, the cancel cancels and revokes that attempt
    only: its row is marked `cancelled` with any failure kept, its revision
    record reads `cancelled`, and `content_owner` is released. The story stays
    in `arc_proposal`; the target, unwritten, is restored as the review target
    at `proposal_ready` with no owner, reading stale if the story's source
    changed since it was planned. The run serving the attempt is asked to
    cancel, its late output is refused, and the Autonomous policy is not run.
    One rule, `reqs.ArcRevisionCancelRefusal`, decides both the write and the
    story's `Cancel revision` row, which is offered while it admits and
    otherwise withheld with its reason; the whole-operation
    `cancel_arc_proposal` row is absent meanwhile. A revision chain the rule
    does not admit, such as a retry whose chain does not resolve, is refused
    (409, `story.arc_proposal.cancel_revision`), never ended whole. A cancel
    that loses the race to the chain's end -- its completion, another cancel,
    then an edit, approval or discard of the target -- and a revise or retry
    whose attempt a cancel ended while it was being dispatched, are refused
    (409, `story.arc_proposal.stale`, `reqs.ArcRevisionStale`) naming the
    winning state with `hashd show <ID>` and the current-proposal decisions as
    the next steps, never the `ready`, `applying`, `none` or `request`
    refusals. The CLI form is the same `hashd story arc cancel <ID>`: the
    server takes this branch while a revision chain's attempt is current.
  - **Discard** (the cancel route with `discard=true`): `discard_arc_proposal`,
    which discards the story's current ready proposal. It is admitted while the
    latest operation's target is at `proposal_ready` with no exclusive holder
    (`reqs.ResolveArcProposalBinding`). The write moves the phase to
    `discarded` with its decider and time and returns the story to its origin,
    with no `content_owner` to clear; it keeps the story's source fields as
    they are immediately before the discard (the proposal's planned-against
    source is never restored), touches no type, ID, child, dependency, REQS or
    clarification, and asks no workflow to cancel (the planning run has ended).
    A repeat when the latest operation's target is already `discarded` replays
    that discard and writes nothing. Any other state is refused (409,
    `story.arc_proposal.stale`). The CLI form is
    `hashd story arc discard <ID>`, which sends `discard=true`.
  - **Stranded-revision discard** (the cancel route with `discard=true`,
    `discard_arc_proposal`): while a revision chain -- a revision attempt, or a
    retry or resume whose chain starts at one -- is `failed` or `needs_input`
    over a stored review target (`reqs.ArcRevisionStranded`), `discard=true`
    throws away the target and ends the attempt in one write: it cancels and
    revokes the stranded attempt (its row `cancelled` with its failure kept,
    pending questions cancelled if in `needs_input`, `content_owner` released),
    so its guidance record reads `cancelled`, discards the target with its
    decider and time, and restores the story to its origin; the Autonomous
    policy is not run. (`discard=false` in the same stranded state ends only
    the revision through `cancel_arc_revision`.) The story's `Discard proposal`
    row reads the same rule; approve and revise stay withheld while the attempt
    is failed or waiting on input. A queued or planning revision may still
    store, so its target's discard is withheld and refused naming the current
    attempt: cancel the revision first. The CLI form is
    `hashd story arc discard <ID>`.
  - **Approval** (`POST /stories/{id}/approve` when in `arc_proposal`, or when
    `approved` with REQS scope owed): the Arc decision service
    (`approveArcProposal`). It acts on the story's current proposal with no
    stale-source refusal: a stale ready proposal is approved and applied. At
    `proposal_ready`, only while no `arcdecision` run of the story is open --
    an earlier attempt's run may still be closing after its refusal returned
    the proposal to `proposal_ready` -- one write
    (`reqs.BeginArcProposalApply`) moves the operation to `applying`, records
    the decider (the requesting user, or the Autonomous policy, which still
    fences `admitReady` to the execution it judged), takes `content_owner` for
    the operation's execution (refused if the story has any owner), and records
    a `story_changed`, published once the start of
    `arcdecision:{project}:{number}` is answered; the run is dispatched
    detached from the request, and the response's outcome is
    `arc_proposal_applying`. An open run refuses the approval (409) and a probe
    that cannot answer is a 503; both are checked before the write, which they
    leave unmade. The probe follows a read of the ready proposal, and the write
    admits only that ready generation (its `phase_changed_at`): one written
    since -- another approval's attempt, refused meanwhile by a run that may
    still be open -- is refused (409) with nothing written. A start Temporal
    refused, or never attempted, returns the operation to `proposal_ready` with
    the Diagnostic, as does an AlreadyStarted start whose open run's memo names
    another execution -- but only while the start window (below) is still open
    as that write reads it, when no other approval can have dispatched an
    application; past it the failure is recorded and the operation stays
    `applying`. One whose memo names this execution and this applying attempt
    (the applying write's `phase_changed_at`; a concurrent approval's start)
    stands; one naming an earlier attempt of this execution records the
    Diagnostic and stays `applying`, since that run may still apply. Any start
    whose run may be this execution's own -- an AlreadyStarted run that cannot
    be read, names no execution, or has closed since (one that applied the
    proposal stands) -- and a start that ended without an answer record the
    Diagnostic and stay `applying`: only an application known to have run
    nothing returns to `proposal_ready`, where a discard is admitted. At
    `applying`, an approval while a run of this execution and attempt is open,
    or inside the start window with no failure recorded, answers
    `arc_proposal_applying` and dispatches nothing; one while another
    execution's or an earlier attempt's run is open is refused (409), writing
    and dispatching nothing; once Temporal confirms no such run is open, it is
    the retry and re-dispatches with no phase change (a definite start failure
    then records the Diagnostic and stays `applying`, since an earlier run may
    have reached REQS); a probe that cannot answer is a 503 that changes
    nothing. Approving an already-`approved` Arc whose REQS write is still owed
    dispatches the `arcdecision` run to finish it and answers
    `arc_proposal_approved`. Concurrent approvals make one `applying` write and
    one run. The CLI forms are `hashd story arc approve <ID>` and
    `hashd approve <ID>`.
  - **Revise and refresh** (`POST /stories/{id}/arc-proposal` when in
    `arc_proposal`, with required `guidance`): revises or refreshes the story's
    current ready proposal. A revise, of a target whose source is unchanged, is
    planned against its current source; a refresh, of a stale target, is
    planned against the story's edited source. Either takes the
    `revise_arc_proposal` self-edge (`reqs.ReviseArcProposal`) and produces a
    queued `revision` attempt carrying the guidance whole as its revision
    guidance, owning `content_owner`, and dispatched through the request's own
    dispatch; the target version is left unchanged and stays stored until a
    stored revision replaces it. The guidance never creates a clarification,
    approves or is read as a command. Guidance that is empty after trimming is
    a 400 (`story.arc_proposal.revise`). When the story is not in
    `arc_proposal`, the same route requests a new Arc proposal. It is admitted
    under `reqs.ResolveArcProposalBinding` with `ArcProposalRevise` before the
    write and again inside it; a refusal is `story.arc_proposal.stale`, and the
    only others are the restart hold and an earlier Arc proposal workflow still
    open (or an unanswerable probe). None writes, publishes or starts anything.
    The CLI form is `hashd story arc revise <ID> -f <guidance>`, the guidance
    inline or a client-side file, sent whole.
  - **Retry** (`POST /stories/{id}/arc-proposal/retry` with `arc_attempt`):
    `arc_attempt` names the failed attempt as read from the story's
    `arc_proposal.attempt_execution_id`; a
    missing or empty one (after trimming) is a 400
    (`story.arc_proposal.retry`) before anything is read. One rule,
    `reqs.ResolveArcProposalRetry`, admits the retry before the write and
    again inside it: the named attempt is the operation's current and
    effective attempt, `failed`, and still holds the story. The write takes
    the `retry_arc_proposal` self-edge (`reqs.RetryArcProposal`) and inserts a
    queued `retry` attempt naming the failed one, carrying the same guidance
    and target (and revision guidance), planned against the story's current
    source, and dispatched through the request's own dispatch; the new
    execution owns the story's `content_owner`. The failed attempt is kept
    whole: its phase, failure Diagnostic and transcript are not written. A
    failed initial chain is retried the same way as a failed revision chain.
    Any other attempt -- planning, ready, cancelled (a cancelled revision),
    or no longer current because another retry won -- is refused (409,
    `story.arc_proposal.stale`) naming the current attempt and its phase; the
    restart hold, and an earlier Arc proposal workflow still open (or a probe
    that cannot say), refuse as the revise does. Two retries of the same
    attempt start one run: the loser is refused naming the queued retry,
    inside the write or by the re-read after its preflight finds the winner's
    workflow open. A revision cancel that lands after a retry commits cancels
    the retry attempt, the one current at its write. Overlapping requests
    serialize into whole committed sequences. A later request that still fits
    the state after the earlier one commits may also succeed (retry then
    cancel of the new current attempt; cancel restoring the unchanged target
    then its discard). Every request that no longer fits is refused
    through the shared stale refusal and writes nothing. The story's `Retry` row
    reads the same rule on the current attempt, so it is offered only for a
    failed current attempt with no live run, its note naming the
    `arc_attempt` to send, and is otherwise withheld with the refusal's
    explanation or the open-workflow refusal's title. The CLI form is
    `hashd story arc retry <ID>`, which sends the `attempt_execution_id` of
    one story read as `arc_attempt`.

  A story in `arc_proposal` always carries the decision rows
  `discard_arc_proposal` ("Discard proposal") and `approve_arc_proposal`
  ("Approve proposal"), each decided by the resolver on the current proposal:
  the discard is offered at `proposal_ready` (and behind a stranded revision
  chain); the approval at `proposal_ready` (including when the proposal is
  stale) while no `arcdecision` run of the story is open (withheld, as the
  approval refuses, while an earlier one is or the probe cannot answer) and, at
  `applying`, only as the retry once the runtime reads `failed` (withheld as in
  flight otherwise). At `proposal_ready` the offered approval's note states
  what it does with each proposed child under the project's mode read now, from
  the plan-ready rule the child release applies (`arcChildPlanReady`), and a
  mode that cannot be read withholds the row and refuses the approval. In
  `queued`, `planning` and `failed` both are withheld with the no-stored-proposal
  reason (except discard behind a stranded revision chain). Beside them it
  always carries the `revise_arc_proposal` row, labelled "Refresh proposal"
  while the review target is stale and "Revise proposal" otherwise, decided by
  `arcProposalReviseRefusal`: offered only while that stored target is the
  effective row at `proposal_ready` with no `content_owner`, with a note
  stating that guidance is required and, for a refresh, that the revision is
  planned against the story's current source while the stored proposal stays
  as stored. It is
  withheld in `queued`, `planning` and `failed` with the decision rows'
  no-stored-proposal reason; at `editing`, at `applying`, once decided, or
  while the story has a `content_owner` with the resolver's explanation, the
  Explanation of the route's 409. A row the resolver admits is still withheld,
  with the title of the route's `story.arc_proposal.request` refusal, while an
  earlier Arc proposal workflow of the story is open or the probe cannot say. Every write of a run publishes while that run is open, so
  the server observes each run it starts -- including one whose start it
  reconciles as its own after Temporal answered that it had already started
  -- and, once that exact run is confirmed closed (a wait that fails while the
  run is still open keeps watching), publishes one live `story_changed`
  frame (reason "its Arc proposal workflow closed") with no `events` row:
  nothing changed for the timeline to record, only what a read derives.
  Clients re-read on it and find the row offered, after a planning run's
  last write or a cancelled run that was still stopping. Observers do not
  survive a server restart, so at startup the server re-arms one for every
  Arc proposal run still open, read from the restart inventory's workflow
  listing, one per run; a run that closes after the restart is announced the
  same way. The announcement is live only: a client not connected when the
  run closes misses it, and its re-read when its event stream reconnects is
  the recovery, as it is for a run that closes while the server is down or
  before the startup re-arm lists it. Every
  phase but `proposal_ready` also carries the `cancel_arc_proposal` row,
  withheld at `applying` and at `editing` with the cancel's refusal reason,
  except while a revision or retry attempt over a stored target is `queued`,
  `planning` or `failed`, whose cancel ends only that attempt. The `approve`
  capability, `accept` and `force_accept` rows are never offered while the
  story is held. A `failed` operation keeps the story in
  `arc_proposal` until it is cancelled.
- **Review-time editing.** At `proposal_ready`, stale or not, the story stays
  in `arc_proposal` and the operator edits its source through the direct
  writers, `POST /stories/{id}/update-criteria` and
  `POST /stories/{id}/update-fields` (`MutateStoryContent` ->
  `reqs.MutateStoryContent`), or through the story edit agent (below), with no
  proposal binding. The one held-story rule (`arcProposalRefusal`, decided with
  the story's latest operation) admits a source edit only at `proposal_ready`
  with no `content_owner` and an origin whose content is not read-only; every
  lifecycle verb and capability stays withheld in every phase. In `queued`,
  `planning`, `failed`, `editing` and `applying` the edit is refused (409)
  naming the phase and `GET /stories/{id}`, and the `update_criteria` row is
  withheld with that reason; at review the row is offered with a note stating
  that the edit leaves the stored proposal as stored and makes it stale when
  the source changes. Inside the edit's write `reqs.AdmitArcProposalSourceEdit`
  resolves the current operation (`ResolveArcProposalOperation`) and admits it
  at `proposal_ready` with no `content_owner` (`arcProposalFence`). An edit
  that loses to an approval meets the story still in `arc_proposal` at
  `applying` and is refused by the held-story rule (`arcProposalRefused`, 409,
  `story.arc_proposal.held`) naming that phase; one that loses to a discard, a
  cancel or a finished approval meets the story in its new status. The edit
  never touches the operation or its stored proposal; one that changes the
  source makes the proposal stale and says so on its `story_changed`. Edit and
  approval both run under the story's writer reservation (`WithStory`), so an
  edit after an approval meets `applying`. **Discard after source edits** keeps
  the edited source; a discard never restores the proposal's planned-against
  source.

  ```mermaid
  stateDiagram-v2
      state arc_proposal {
          proposal_ready --> proposal_ready : direct source edit
          proposal_ready --> editing : agent source edit
          editing --> proposal_ready : edit finished, failed or timed out
          proposal_ready --> applying : approve
          proposal_ready --> discarded : discard
      }
  ```

  **Agent edit at review** (phase `editing`). The existing story edit agent
  edits the source through the route, workflow and PM section:
  `POST /stories/{id}/edit`, with no proposal binding. The story stays in
  `arc_proposal` throughout and never takes the story `editing` status. The
  route admits it by the held-story rule and the origin status's own
  `start_edit` edge and guards (`arcProposalStartEditRefusal`; an `approved`
  origin requires `story_has_no_workstreams`), then enters it with
  `reqs.EnterArcProposalSourceEdit` on the current operation and dispatches
  `edit:{project}:{number}` naming the editing generation; the entry's
  `story_changed` is published once the start is answered. A dispatch that
  fails ends the phase back at `proposal_ready` with the dispatch's
  Diagnostic. The story's `start_edit` row, labelled "Edit source
  requirements", is offered only at `proposal_ready` and withheld with the
  phase's or the guard's reason elsewhere. The CLI form is `hashd story edit <ID> -f <feedback>`. Inside the PM section `RunEditBegin` acquires the reservation
  (`AcquireArcProposalSourceEdit`, stamping `editing_started`) with the edit
  stage `arc_proposal`, and prompts the agent with the story as it is, shown
  with the status the operation took it from; a begin that cannot acquire
  ends the phase. The result is written as an ordinary edit writes one --
  content, REQS anchoring, intent capture -- and the operation leaves
  `editing` for `proposal_ready` in the same transaction
  (`EndArcProposalSourceEdit`), its stored proposal never rewritten; no size
  offer is taken. Like an ordinary edit's `edit_complete`, that end sets the
  operation's `origin_status` to `draft`, so the agent-written content is
  accepted again: a later cancel or discard returns the story to `draft`,
  never straight to `approved`. A direct field edit at review leaves
  `origin_status` as it was. A result that asks open questions applies
  nothing -- its attempt skips the REQS anchoring write -- and stores no
  clarification, since no answer route accepts one on a held story: the edit
  ends failed with every question whole in its `edit_diagnostic`, and the
  operator edits the source directly or discards the proposal. A failed
  attempt, refusal or lost result never moves the story to `draft_failed`:
  the phase ends at `proposal_ready` with the whole Diagnostic as
  `edit_diagnostic`. Every end of the phase checks the requirements-write
  marker on the story as its own write reads it, and is refused while the
  marker's REQS lock is held, as the `draft_fail` guard refuses an ordinary
  edit's failure. A late result -- its phase already ended, timed out or
  taken by another edit -- fails the owner and phase fence and writes
  nothing. Housekeeping ends an acquired edit past
  the editing timeout (`editingTimeout`, measured from `editing_started`)
  back at `proposal_ready`, recorded as timed out; an entry no execution has
  acquired is left inside its start window (`arcDecisionStartSettled` on
  the entry's `phase_changed_at`: the route commits `editing` before it
  starts the workflow) and while its edit workflow may be open (a probe
  that cannot answer counts as open), and ended once both are over,
  recorded as never started. A source the edit changed makes the proposal stale,
  as a direct edit does.

  The three operation writes (`server/internal/reqs/arc_proposal.go`) each
  run inside `WithStory` recording a `story_changed` published after commit. `EnterArcProposalSourceEdit` is the reservation, bound as the
  direct edit is (`AdmitArcProposalSourceEdit`): it moves the ready proposal
  to `editing` in the ready generation it admitted
  (`BeginArcProposalSourceEditCAS`, conditioned on `phase_changed_at`),
  clears the last edit's `edit_diagnostic` and sets no owner; its new
  `phase_changed_at` is the edit's generation. `AcquireArcProposalSourceEdit`
  binds `content_owner` to the edit's execution only while the operation is
  `editing` in that generation and unowned (the owner's repeat is a no-op).
  `EndArcProposalSourceEdit`, named by that owner, or by the generation alone
  while nobody acquired, returns the operation to `proposal_ready`
  (`EndArcProposalSourceEditCAS`, a new ready generation), removes
  `content_owner`, `editing_started` and the requirements-write marker --
  holding the REQS lock the marker names across the write, refused while it
  is held -- and records a failure's whole Diagnostic in `edit_diagnostic`. A late or foreign owner, another generation or another
  phase is `ErrStoryOwnership` and writes nothing. While the edit runs the
  approval and the discard are refused by the resolver
  (`story.arc_proposal.stale`, saying an agent edit of the source is running),
  and a direct edit by the held-story rule (`arcProposalRefused`,
  `story.arc_proposal.held`, naming the `editing` phase).
- **Autonomous policy** (`ApproveArcProposalAutonomously`): when the plan step
  stores a proposal, the `arcproposal` workflow runs one more leg, retried
  for infrastructure faults (three attempts, heartbeating), that reads the
  project's mode at that moment (`config.LoadProjectConfig` +
  `EffectiveAutonomy`, the rule the breakdown acceptance uses). In
  `autonomous` mode it approves exactly the stored version and source
  revision through the Arc decision service above -- the same `applying`
  write and `arcdecision` dispatch, with the decider recorded as
  `autonomous_policy` -- and every refusal or start failure follows that
  service's rules. In any other mode it does nothing and the proposal waits
  at `proposal_ready` for an operator. A config it cannot read is recorded as
  the operation's decision Diagnostic (`reqs.RecordArcProposalReadyDiagnostic`,
  under the operation's fence) and the proposal waits; so are the decision
  service's refusal (a source changed since planning, say), whole, and
  retries that run out. An operation already decided or moved on is left
  untouched. Being a workflow leg, it resumes across a worker or server
  restart between the store and the approval. Each ask is a restart-hold
  boundary ("before the Autonomous approval of the Arc proposal"): a hold in
  force, including the pre-boot hold a restarted server's worker resumes
  under, is waited out first, and a hold that refuses the approval itself
  sends the leg back to that boundary rather than ending it, so a restart
  never drops the approval. It runs once per stored
  proposal: a mode changed afterwards triggers nothing. It never discards,
  and it never answers a clarification; the CLQ breakdown acceptance is not
  reached for a held story.
- **Awaiting-decision marker**: each time a proposal comes to await an
  operator's decision it records one `arc_proposal_awaiting_decision` events
  row (a `timeline_entry` frame after commit), whose data names the
  execution and its ready generation (`ready_since`,
  the `proposal_ready` write's `phase_changed_at`); the read matches a marker by execution and ready generation alone. It is written in the
  write that leaves the proposal waiting: `reqs.RecordArcProposalReadyDiagnostic`,
  the `ReturnArcProposalToReadyCAS` leg of a refused application (except the
  Autonomous policy's own failed start, which its approval leg retries),
  `reqs.EndArcProposalSourceEdit` returning an agent edit of the source
  (ended, failed or timed out) from `editing` to review, and, for a
  stored proposal the policy left waiting, the workflow's
  `ArcProposalAwaitDecision` leg (`reqs.RecordArcProposalAwaitingDecision`,
  under the operation's fence). A generation is marked once; a proposal the
  policy decided, an application that stays `applying`, and a fenced or
  rolled-back write record none.
- **Application** (`applying` -> `approved`): the split application
  (`applyPlanSplitProposalTx`) under the Arc decision binding, its database
  half in one transaction and its REQS scope written after that commits
  (`server/internal/api/story_arc_decision.go`). It is admitted only while the
  operation is the story's current one at `applying`, still owns the story,
  and the story's `ArcProposalSourceRevision` is the one the proposal was
  planned against; the content lock does not refuse it. The write converts
  the source to an Arc (same ID), applies the parent revision, allocates IDs
  for exactly the proposal's children, links them to the Arc, resolves their
  dependencies from child keys to those IDs (a dependency on the source or an
  unknown key refuses the whole write), checks the REQS scope still applies
  (`CheckSplitScope`; a stale scope refuses the whole write), records the
  planner's intent capture for the source and every child, takes
  `approve_arc_proposal` to `approved`, clears `content_owner`, and records
  `approved` with its time and the key-to-story mapping, keeping the decider
  the `applying` write recorded. Every `story_changed` is written in the
  transaction and published after commit. Then the REQS scope is written
  through `ReconcileSplitScope` with provenance `hashd-arc-decision:
  <project> <story> <execution>`, its commit recorded like every
  REQS write, as the decision's: the deciding user's, or the system's for a
  policy decision. An operation already `approved` -- by this run or a
  competing one -- answers with its recorded mapping and writes nothing but
  a REQS scope not yet finished (`SplitScopeFinished`: its commit is not in
  the upstream's history, or its write left an intent open) -- a run that
  committed the database half and stopped before the REQS write was
  published -- so a repeat of the application, or a repeated approval,
  finishes it, and the operation is applied once. A failure reports whether
  it stopped before REQS could be written or at the REQS write after the
  database half committed.
- **Application run:** `arcdecision:{project}:{number}` (the legacy
  `arcdecision:{project}:{story}` for a run started before story workflow IDs
  moved to the number)
  (`temporal.DispatchArcDecision`, singleton, its memo naming the operation's
  execution and applying attempt), dispatched by the approval. The
  number survives the retype the application makes, so the run keeps its ID,
  and the runtime probe keeps finding it, across that retype. Its apply leg runs the application
  above; the leg's RetryPolicy retries infrastructure faults (three attempts,
  heartbeating), and a repeat converges on the one application. A refusal is
  outcome data, never retried, and records the operation's outcome under its
  fence, bound to the applying attempt the run serves, so a late record of an
  earlier attempt writes nothing (a record leg retried like the apply, since
  a repeat converges) with
  the Diagnostic whole as the decision Diagnostic and a `story_changed`:
  - refused **before REQS could be written** (on a run's first attempt, with
    no scope commit recorded for the decision's REQS write, its open intents
    resolved first -- an earlier run the approval re-dispatched after may have
    written one, and a commit message naming the decision is no proof; a
    refusal on a retried attempt may follow an earlier attempt's REQS write): the
    operation returns to `proposal_ready` with its decider cleared and
    `content_owner` released in the same write, so approve and discard are
    offered again; nothing is converted or created;
  - refused **after the REQS write**, or **retries exhausted**: the operation
    stays `applying`, since REQS may hold the scope commit the database does
    not record; the Diagnostic names that commit's provenance. Neither cancel
    nor discard ends it; the approval re-dispatches it once its run is
    confirmed closed.

  After the commit the release leg sends the Arc's ready children into
  planning through the stranded-pending recovery pass and records, per child
  key in the decision's `child_story_ids`, what became of each:
  `released` (left `pending`, its planning dispatched; a child whose dispatch
  was refused, or that is `draft_failed`, is `failed` -- the leg waits for the
  pass's backgrounded dispatches to answer before it records), `waiting` (created
  `pending` on sibling prerequisites; it is released when they are
  implemented), `draft` (supervised mode creates a child that waits on nothing
  as a draft for the operator) or `failed` with the pass's error (the
  stranded-pending sweep retries it). Outside supervised mode a child that
  waits on nothing is created `pending` and released here. A release failure
  never rolls back or recreates the structure; a repeated release moves only
  children still stranded in `pending` and keeps a child already recorded
  `released`. The story read serves the records as `child_releases`.
- **Reads:** `GET /stories/{id}` embeds the story's latest operation whole
  as `arc_proposal` (guidance, source revision, the keyed proposal, the
  failure as a Diagnostic, the decision, the last agent edit's
  failure as `edit_diagnostic`); a cancelled or discarded one stays as
  history. It reads the operation through the one resolver
  (`reqs.ResolveArcProposalOperation`): `phase` is the effective phase;
  `proposal`, `source_revision` and `stale` are the review target's, with
  `proposal_id` and `proposal_created_at` naming its `arc_proposals` row;
  `attempt_execution_id` and `attempt_kind` (`initial`, `revision`, `retry`)
  are the current attempt's, a retry's target read through its chain of
  retry references and served as `attempt_target_proposal_id`, the
  `arc_proposals` row that stored the proposal it plans against.
  `arc_proposal.history`
  serves the operation in order, whole and never truncated: every stored
  proposal with its proposal, its `arc_proposals` row identity (`id` and
  `created_at`), outcome (`current`, `superseded` with `superseded_by_id`
  naming the next stored proposal's row, `approved`, `discarded` --
  supersession is derived from a later stored proposal, so the superseded row
  is never rewritten) and the decision and edit Diagnostics recorded on it; the initial guidance; every revision guidance record
  with its `target_proposal_id`, the row that stored the proposal it plans
  against, requesting user, request time and status
  (`active`, `consumed`, `cancelled`, the rule planning reads); and every
  attempt with its execution, kind, retry reference,
  `target_proposal_id`, the row of the proposal it plans against, outcome
  (`queued`, `planning`, `failed`, `cancelled`, or `stored` with the
  `proposal_id`, the row that stored it) and failure Diagnostic. Every
  row identity a stored proposal reference carries names the `arc_proposals`
  row of the operation's own attempt that stored the proposal; the stored
  version a row names stays the server's internal key its resolution reads
  (the storage and internal-resolution descriptions above), never served.
  Each history proposal also carries `comparison`, which the server computes
  on read from the stored proposals of the same operation and never stores. A
  proposal's predecessor is the target of the attempt that stored it,
  read through its chain of retry references: a revision's own target, and for
  a retry the target of the revision its chain starts at. A proposal stored by
  an initial attempt, or by a retry whose chain starts at one, has none, nor
  does the first proposal of a later operation after a discard; its
  `comparison` says so (`status` `no_predecessor`). Otherwise (`status`
  `compared`, with the predecessor's `predecessor_id` and
  `predecessor_created_at`) it states the children carried
  forward, added and removed by key, each with its title; every added child's
  declared `derived_from`, whole, with the combined children (two or more
  target keys) and the split target keys (declared by two or more added
  children); for each carried child whether its title, problem and acceptance
  criteria sketch changed, with both values whole when one did; the dependency
  edges added and removed; and whether the REQS scope's retained and excluded
  texts changed, with both served whole, or that only one proposal has a REQS
  scope. Derivation never moves a key between carried, added and removed, and
  nothing is inferred from text similarity. A stored record that does not
  decode refuses the read; no partial comparison is served.
  A Diagnostic recorded on an attempt or a proposal
  stays readable there whichever attempt is current and once a later attempt
  supersedes it; no read or refused request clears it.
  While the story is in `arc_proposal`, the story read, `GET /stories` and
  `GET /dashboard` also carry `arc_proposal_phase`, the current attempt's
  `arc_proposal_attempt_kind`, read in the same snapshot, and the
  server-computed `arc_proposal_runtime` (`arcProposalRuntime`):
  `queued`/`planning` -- of an initial, revision or retry attempt alike --
  read `running`, or `interrupted` once Temporal confirms no `arcproposal` run of
  that attempt's own execution is open (none open, or the open run's memo
  names another execution; a probe that cannot answer reads `running`; one
  probe budget per read); `editing` reads `running` while the agent edit's
  edit run (either form of its ID) may be open or inside the edit's start window
  (`arcDecisionStartSettled` on the entry's `phase_changed_at`: the route
  commits `editing` before it starts that run), and `interrupted` once the window
  has passed and Temporal confirms the run is closed, on the same fail-alive
  probe; `proposal_ready`
  reads `awaiting_decision`; `failed` -- the failed attempt's own row, of
  any kind -- reads `failed`;
  `applying` reads `running` while an `arcdecision` run of this execution and
  applying attempt may be open (a memo naming no attempt cannot be told
  apart), and `failed` once Temporal confirms none is (closed without
  finishing), on the same fail-alive probe -- except inside the start window
  (`arcDecisionStartWindow`, three `dispatchCancelBudget`s after the applying
  write: the start, its settle probe and its failure record), where the run
  may not be started yet and the operation reads `running` unless a failure
  is recorded. Past the window a closed run reads `failed` whether or not
  anything recorded it (the server died before the start, or the run closed
  when its record leg failed), so the retry is offered.
  The same reads carry the stale fact: `arc_proposal.stale` on the whole
  operation and the compact `arc_proposal_stale` beside the phase, both from
  one rule (`reqs.ArcProposalStale`) on the review target: the operation holds
  the story with a stored proposal whose row is `proposal_ready`, `editing` or
  `applying` -- a revision or retry attempt running against it included -- and
  the story's `ArcProposalSourceRevision` is no longer that row's
  `source_revision`. It is
  derived on read from the story row and its operation read in one snapshot.
  The revision hashes only the operator-authored source -- title, type,
  target repo and dependencies from their columns, and the explicit data
  field list `arcProposalSourceKeys` (problem, source refs, non-goals,
  acceptance and descoped criteria, planning feedback) -- so operation and
  run bookkeeping (`content_owner`, the status mirror, `editing_started`,
  `content_applying`, `dropped_edits`, `failure_cause`) leaves it unchanged:
  a running agent edit reads stale only once it has changed that content, and
  one that fails without changing it leaves the proposal fresh. Staleness is
  informational at review: approval stays offered and accepted on a stale
  proposal, and the revise row is labelled "Refresh proposal" to replan against
  the edited source.
  Phase changes publish `story_changed`, so clients reread rather than derive;
  the request publishes its reservation only after the start is answered, so
  the reread it prompts never finds a run that is about to start.

- `proposal_ready` is the single decision point every mode starts from. The
  planning workflow applies nothing itself and creates no clarification; its
  only mode read is the Autonomous policy leg above.

### Arc abandonment

Closing an Arc (`hashd close <arc-id>`) or transitioning it to `abandoned`
requires every attached child to be `abandoned`. An `implemented` child still
blocks abandonment. The server reads eligibility after reserving SQLite's
writer and before the abandonment CAS, in the same transaction, coordinated
with child admission's reservation. If admission lands first, the child blocks
abandonment; if abandonment lands first, admission refuses the abandoned Arc.
An Arc is never implemented, so it has no workstream, PR or run for close to
tear down before that check. A refusal preserves the Arc, children and their
links and runs no terminal effects: event publication, workstream teardown,
suggestion release, documentation, WIP cleanup or run-directory pruning. A
childless Arc or one with only abandoned children can close without cascading
changes to children.

The refusal names the Arc and every blocking child with its current status.
Inspect the blockers with `hashd show <child-id>` and close eligible children
with `hashd close <child-id>`. Finish delivered work through the normal child
implementation and merge workflow and `hashd story complete-arc <arc-id>`
when its guards pass (the server also completes eligible Arcs automatically).
Completion alone never satisfies abandonment eligibility, and implemented
stories have no transition to abandoned. Existing inconsistent abandoned Arcs
and their attached children are left unchanged.

### Arc completion (approved -> implemented)

An approved Arc is completed by `complete_arc`, whose guards are the one rule:
every non-abandoned child implemented (`arc_is_complete`) and no prerequisite
holding the Arc back (`story_prerequisites_implemented`). The operator runs it with
`hashd story complete-arc`; the server runs the same transition itself when a
move can have finished the Arc's work. A draft Arc whose rule already passes
is first accepted by the server through the `accept` edge, then completed;
each move records its own `story_changed`.

```mermaid
stateDiagram-v2
    arc_proposal --> approved : approve_arc_proposal
    draft --> approved : accept (server, when the rule already passes)
    approved --> implemented : complete_arc (operator, or the server when a child or prerequisite finishes)
```

- **Triggers.** After a story's move to `implemented` or `abandoned` has
  committed, the server evaluates the story's own Arc (`arc_id`) and every
  Arc whose `depends_on` lists it: a child implemented or abandoned, a
  prerequisite implemented or abandoned. The moves that evaluate are the
  generic story transition (which carries the operator's complete-arc, so a
  completed Arc evaluates the Arcs that depend on it in turn), the close
  route's abandon, and both abandons of the cancel route.
- **Catch-up.** The housekeeping sweep's stranded-dependent recovery leg is
  the catch-up path for an Arc whose rule already passes with no move left to
  trigger it -- finished before the server completed Arcs itself, or after a
  lost trigger. Each pass reads the project's stories once and runs the same
  evaluation on every `draft` or `approved` Arc, with the reason "completed by
  the server: the housekeeping sweep found its work finished". One Arc's
  fault does not stop the others; a fault adds to the sweep's error count, a
  refusal does not.
- **Skips.** Only an Arc that is `approved` or `draft` and has no
  `content_owner` is a candidate; an Arc in any other status, or owned by an
  in-flight operation, is left as it is and nothing is recorded. A draft Arc
  whose rule fails stays draft, with no event and no record: the server never
  accepts an unfinished draft Arc.
- **Draft Arcs.** For a draft Arc the server first moves it draft ->
  accepted through the `accept` edge, judging the rule with `complete_arc`'s
  own guards and the edge's `story_prerequisites_implemented` inside that
  write, and records `story_changed` (status `approved`, reason "accepted by
  the server to complete the Arc: ..."). It then runs `complete_arc` on the
  approved Arc as below. These are two writes: if the completion fails after
  the accept committed, the Arc is left approved and the next evaluation
  completes it. The accept acts for nobody, so it applies no ownership check
  and leaves the Arc's owner as it was.
- **The write.** A candidate runs `complete_arc` through the generic
  transition's write, so its guards are judged inside the write against the
  Arc as read. A completion records `story_changed` with the reason
  "completed by the server: its last child STORY-x was implemented" (or
  "... its prerequisite STORY-x was abandoned"), cleans up WIP markers,
  documents the terminal story and releases the stories waiting on the Arc,
  exactly as the operator's complete-arc does.
- **Refusals and races.** A guard refusal by its rule is silent. So is a lost
  race: the Arc changed since it was read, or is already implemented (a
  manual complete-arc or a concurrent evaluation), so it moves once with one
  event set.
- **Failures.** Any other failure is logged and recorded as a failed
  `arc_completion` operation_result on the Arc, naming the trigger and the
  cause: a database or write fault, a guard that could not read what it
  judges, and a fault in a completion's own post-commit effects after the Arc
  moved: its `story_changed` record, or its dependency handoff -- a failed
  step, or a dispatch surface that could not be read or reached. A handoff
  deferred by a restart hold is not a fault and records nothing, as in merge
  finalization: the stranded-dependent recovery releases those dependents
  after the hold. When
  the project scan itself fails, the record goes on the story's own Arc, or
  on the story when it has none. The record is written on a context of its
  own, so a request that ended after the move committed still leaves it. It
  never changes the triggering move's response, status or committed state,
  and a committed abandon is evaluated even when its own event record fails.
  The cancel route evaluates after releasing its execution admission: a
  completion's handoff reads the hold store under the hold gate's read lock,
  which the admission already holds.
- **Retiring a failure.** Every completion, by the operator or the server,
  records a succeeded `arc_completion` operation_result, which retires an
  earlier standing failure from the Arc's error surface and keeps its record.
  A failure in that completion's own effects is recorded after it and stands,
  with one exception: a failure that is the dependency handoff's alone, and
  left its dependents pending, stands only while a dependent the completion
  releases is still pending. A handoff step that failed after its dependent
  left pending (its dispatch failed and recording that failed too, so the
  dependent sits queued with nothing recorded) is not that exception and
  stands. The
  stranded-dependent recovery (housekeeping, `hashd plan reset`) releasing
  them writes nothing on the Arc, so the story read derives the retire from
  the dependents leaving pending.

---

## Suggestion Lifecycle

Planning claims store the story's project-scoped number in `suggestions.story_id`
(decimal text under the column's TEXT affinity) and as a number in `data.story_id`.
Writers resolve incoming aliases through `storyref.Resolve`; ownership, completion,
revert, live-import association and archive cleanup use project and number.
List/detail reads project both fields back to the target's stored textual ID.
Migration 000174 converts each recorded field independently and preserves missing,
null, blank and unresolved references; `links_legacy` bits 4/8 distinguish kept
column text and pre-existing non-text mirrors. Kept text never becomes a lookup
fallback. Suggestion-claim housekeeping looks up numeric links only in their
project and rechecks the scanned association transactionally before release;
its timeouts and workflow liveness probes are unchanged.

`hashd plan dismiss <S-id or position> [--reason "..."] [-y]` marks an available
suggestion as not planned through `POST /suggestions/{id}/transition`, recording
the acting user, timestamp and complete optional reason. Positions use the current
actionable working-list order; S-id labels resolve against the complete project
inventory, including blocked suggestions and rows whose state the server refuses
(claimed, done or dismissed). Without `-y`, confirmation requires a terminal and
an affirmative answer before mutation.

`hashd plan list --dismissed` lists dismissed suggestions with their stable
S-id, full title, actor, dismissal timestamp and complete reason, including
multiline reasons. Dismissed suggestions have no actionable position.
`--limit <positive decimal count>` changes that display window;
`hashd plan list --dismissed --limit all` shows every dismissal. Every result,
including an empty one, identifies the selected window and total and shows how
to request all rows. This window does not cap the dismissal set used for
suppression. `--all` includes every status and cannot be combined with
`--dismissed`; `--limit` is supported only with `--dismissed`. Missing, invalid
or unrepresentable counts and conflicting flags produce Diagnostics. Failed
delivery or output fails the command rather than reporting partial success.

Suggestions are created by `hashd plan` phase 1 (REQS discovery), or imported
from a tracker the operator picked from (`POST /suggestions/import`), and stored in SQLite (`suggestions` table). `origin` says
which: discovery replaces only its own `available` suggestions, so an imported
one survives rediscovery. Importing never starts planning -- an imported
suggestion is claimed like any other, and the claim hands its tracker item to
planning as a selected reference and keeps it on the story
(`import_reference`).

Planning creates the third kind (`origin` `planner`): when the planner scopes a
story to part of a requirement and lists the rest in its reply's `deferred`
list, the planning result's own write records each entry as an `available`
suggestion with `depends_on: [<the planned story>]`, its data naming that story
in `deferred_from` and recording in `deferred_from_anchored` whether that
planning landed a WIP region of the story's in REQS. A claim of one whose story did not plans as the ad-hoc
origin `deferred`; one whose story anchored plans as `discovery`. It is blocked until that story is implemented or closed
(`implemented` or `closed_by_person`); an `abandoned` story no longer blocks it. It is
claimable from then on, with no discovery run between; a directly created story
records its deferred work the same way. A later planning of the same story
replaces that story's `available` planner suggestions, so a re-plan never
duplicates them; one already claimed stays. Discovery keeps every `available`
suggestion it did not produce and shows them to its agent as existing work.
Abandoning the planned story changes nothing here: like any suggestion whose
story dependency is abandoned, it stays listed and blocked, naming that story.

An item is imported in a project while any record of its import exists there:
an open (`available`/`planning`) suggestion with its identity, or a story that
carries it, whatever the story's status -- archiving deletes the suggestion,
not the story, and a clone copies it. It becomes importable again only when no
such record remains; a claimed suggestion whose story was deleted blocks
nothing. The identity is connector + connection (its `REMOTE_SCOPE` form) +
item id, per project; attaching one item to several stories as a reference is
never limited. The import applies this rule inside one `BEGIN IMMEDIATE`
transaction, so concurrent or retried imports leave one record and the others
are refused naming it; `GET /connectors/search` returns the same rule's
advisory `imports` marks for the page's items, and `POST
/suggestions/import/marks` for any batch of items.

```mermaid
stateDiagram-v2
    available --> planning
    planning --> in_progress
    planning --> available : failure/timeout
    in_progress --> done
```

| Stage | Description |
|-------|-------------|
| `available` | Ready to be selected |
| `planning` | Story creation in progress (15 min timeout) |
| `in_progress` | Story created, workstream active |
| `done` | Workstream completed |

**Note on tech tree suggestions:** the tech tree planner (`hashd plan` phase 2) produces a separate, ephemeral artifact class — "tech tree suggestions" — that does NOT enter the `suggestions` table and has no lifecycle states. They live only in the server's memory and disappear on the next discovery. They never cross the agent boundary. See `DAS_PLAN.md > Story Dependencies, Thin Slicing, and the Tech Tree` for details.

---

## Requirements Lifecycle

How REQS and SPEC are kept, owned and changed is in [docs/REQS.md](docs/REQS.md):

- [A story's claim, stage by stage](docs/REQS.md#a-storys-claim-stage-by-stage)
- [Spec Mode](docs/REQS.md#spec-mode)
- [Document Update Flow](docs/REQS.md#document-update-flow)
- [Critical Invariants](docs/REQS.md#critical-invariants)
- [Manual Artifact Inspection and Edits](docs/REQS.md#manual-artifact-inspection-and-edits)
- [Failure Modes](docs/REQS.md#failure-modes)
- [WIP Tag Conflicts = Scope Overlap](docs/REQS.md#wip-tag-conflicts--scope-overlap)
- [Descoped Criteria Lifecycle](docs/REQS.md#descoped-criteria-lifecycle)
- [Artifact Edit Locks (REQS / SPEC)](docs/REQS.md#artifact-edit-locks-reqs--spec)

---

## Execution Model

### Temporal Workflows

Each long-running operation runs as a Temporal workflow under a singleton workflow ID, so a duplicate dispatch fails instead of double-running:

| Workflow | Purpose | Trigger |
|------|---------|---------|
| `run:{project}:{ws}` | Execute micro-commit loop | `hashd run` |
| `plan:{project}:{number}` (legacy `plan:{project}:{story}` until a run started before the move closes) | Create a story | A suggestion claim or direct planning |
| `merge:{project}:{ws}` | Merge to main and archive | `hashd merge` |

The other operations (resolve, edit, docs, discovery, detect, plan-split, add-commit) follow the same singleton-ID pattern;
an edit runs as `edit:{project}:{number}`, a plan-split as
`plansplit:{project}:{number}`, an Arc proposal as
`arcproposal:{project}:{number}` and an Arc decision as
`arcdecision:{project}:{number}`. A committed story milestone posts its
documentation notes as `storynote:{project}:{number}:{kind}:{occurrence}` and
delivers its connector event as
`connectorevent:{project}:{number}:{kind}:{occurrence}`, one run per
occurrence of the milestone, refused on a second dispatch of that occurrence
whether the first is still running or has closed. A person's retry of a story's
outstanding notes runs as `storynote-retry:{project}:{number}`, refused while
one runs and started afresh by a later request once it has closed. In these story workflow IDs `{number}` is
the story's stored `stories.number` in plain decimal, taken from the loaded
story record, so every reference to one story dispatches under one ID. PM-artifact mutations additionally serialize through the `pm:{project}` section, and the `housekeeping` sweep fires from a Temporal Schedule every 5 minutes. `hashd project describe --suggest` and `hashd project tech --suggest` dispatch the same way under `pmdescribe:{project}:{target}` (target `description` or `tech`): the CLI POSTs `/projects/{name}/describe` or `/tech`, the server runs the `pm_describe` agent stage server-side, and the CLI renders the result from the `pm_describe_completed` event -- so the agent runs on the server in both local and team mode and the CLI never invokes an agent itself. `hashd directives ai-edit` dispatches the same way under `directivesedit:{project}:{level}` for the global and project levels, and `directivesedit:{project}:workstream:{ws}` for a workstream's (one ai-edit per document at a time): the CLI POSTs `/directives/{level}/ai-edit`, the server sends the pm_edit agent stage to a runner (one chosen for the requester at the global and project levels, the story's assigned runner, as its owner, for a workstream's), the CLI renders the proposal from the `directives_edit_completed` event, and nothing is saved without the operator's explicit confirmation.

#### Restart in-flight inventory

`GET /inflight` is the cross-project list of work a stop would kill, and it is
**all-or-error**. Both legs are ordinary dependency calls -- the entity scan
reads each project's database, the workflow leg runs one paged Temporal
visibility query per project and collects every page -- so each either answers
completely or fails the whole inventory with an error. There is no partial
board, no "degraded" flag, and no failed scan is converted into an empty success
-- a complete inventory may be empty, which is a quiet stack rather than a
failure. A listing that died after an earlier page arrived, a database that will
not open, a sidecar that never answered, or a spent budget all return the same
refusal (`inflight.incomplete`).
`unchecked` remains on a successful answer and is not a failure -- it names what
the inventory structurally does not cover (a registry family it never queries, a
project with no database yet, an entity state it does not classify).

A recorded pause can outlive the engine's workflow history. For an
`implementing / idle` workstream with no runner or execution claim, live
agent invocation or listed open execution, an exact `run:` lookup returning
NotFound leaves the workstream off the board only when the latest run
matches the newest dispatch ID and holds the pause position Go would
resume. A later dispatch invalidates that evidence. Restart leaves the
paused work and its resume position untouched.

A dead merge is reported as already stopped, not as work to wait on. A
workstream at `merging` whose current merging substage has a stage failure
recorded since it was last entered (the record half of the dead-merge
judgement) has its merge read exactly: the latest `merge:` run and the
`mergelock:` run held for it. When neither has a pending activity and the
listing attributes no other open execution to the workstream, its row and its
`merge:` / `mergelock:` lines leave `items`, and it is listed under
`human_stopped` naming the failed stage and `hashd merge <ws> --abort`. A merge
with a pending activity on either run, or with no recorded stage failure, is
listed. A workstream read that fails fails the inventory; it is never read
as stopped.

The stop paths (`hashd restart`, `hashd restart server`, `hashd stop`) read
that answer through one gate (`runStopGate`, `cli/restart_wait.go`), which
holds, waits for every row to report a boundary it acknowledged, and never
renders a failed read as a clear board. What a stop DOES about an inventory it
could not take is that gate's decision, not the inventory's.

Project description owns its map/reduce attempt through completion; step
failures become warnings rather than aborting the aggregate. Human gates park
the run until an operator decision. Implementation details are in
[project description](docs/ARCHITECTURE.md#project-describe-map-reduce-project-add).

### Workflow Lifecycle

```mermaid
stateDiagram-v2
    [*] --> RUNNING : hashd run
    RUNNING --> PARKED : human gate (awaits signal)
    PARKED --> RUNNING : hashd approve/reject (human-gate signal)
    RUNNING --> HELD : restart hold at an eligible boundary (acknowledged, awaits release)
    HELD --> RUNNING : release (execution-hold-released signal; re-check finds no hold)
    RUNNING --> COMPLETED : all commits done
```

A human-gate park (`PARKED`) and a restart hold (`HELD`) are different waits with different owners: the first waits for a person's decision and a restart never answers it; the second waits for the hold to be released and no person's decision is involved. See **Restart holds** below.

### Restart holds

Stopping hashd-server stops its in-server Temporal worker, and every activity it is running dies with it. `hashd restart`, `hashd restart server` and `hashd stop` therefore put a **restart hold** in force first and wait until every affected workflow is at a stopping point. Running stages finish under their own existing timeouts and retry policies; the hold only keeps the next unit of work from starting. There is no restart-specific wait limit: no countdown, no wait-timeout flag or setting, no derived ceiling. The wait ends when every item is ready, or when the operator cancels it (Ctrl-C/SIGTERM) or runs the `--force` form. No request, transport or probe timeout ends it or releases the hold. `hashd backup create` takes the same restart hold through the same gate and wait before it copies the stores; it stops nothing, and it releases the hold when it ends, whether or not a backup was written.

**Admission.** While any server-wide hold row exists, every request that would dispatch, signal, cancel or close workflow execution is refused with a 409 Diagnostic sourced `hold.restart` that names the hold and the command to retry afterwards. That covers the operator verbs -- run, approve, reject, answer (story, workstream and the final clarification answer), plan (new/quick/claim/retry/discover/split), replan, reset, close, workstream remove/delete, project remove, story run and cancel, docs, merge and AI resolve, add-commit, PR create and push, detect, and a new artifact-lock acquire, cancel or override -- and every machine-originated start through the same engine chokes (`dispatchWork`, `signalHumanGateTemporal`, `closeRunExecution`, `cancelDispatchedWork`): startup resume, `ResumeWorkstream`, the post-merge dependency handoff (whose refusal leaves the child `pending` for the planning reconcile, as any declined handoff does). A route refuses before its first side effect; replan, reset, close and remove are refused because closing a held run discards it (the runner workflows run no cleanup on cancellation). Heartbeat and release of an artifact lock someone already holds stay open, so current work can finish. A runner's capacity refuses no request: work that would start on a full runner is dispatched and waits at its run's boundary for a slot (the wait for a runner slot, below).

**Eligible boundaries.** A workflow holds itself, only where no activity is running:

| Family | Boundary |
|---|---|
| run cycle (`run-cycle:`) | before every runner substage starts, except `commit`: QA gate -> commit -> push is one unit, held only before `qa_gate` |
| run (`run:`) | before provisioning, a fresh run's first boundary once it has begun; between micro-commit cycles; before continue-as-new; the human-gate decision, where auto-continue becomes a hold; a decision a park returns (the review gate, the agent-stop gate), before it runs anything on the runner; before the merge gate (after final review approves, in the review-first workstream end; ahead of the gate's prepare phase in a gate-first one); between the merge gate and final review (ahead of final review in both orders); and, on a hold-requested signal only, at a park already waiting on a human decision (the review gate, the agent-stop gate), whose check asks for no runner slot |
| planning, edit, AC amendment (`plan:`, `edit:`, `acamend-apply:`) | acquiring the `pm:{project}` section, where their work starts (sections that wait with a deadline -- housekeeping -- are not held there) |
| housekeeping | skips its whole tick and records `skipped_held`; the next tick after release is the recovery |
| story rebase (`rebase:`) | before its first stage on the runner, an undo-only rebase's undo included; before the conflict agent resolves a conflict, or the step the operator's fix continues with; before its undo when its conflict gave the runner slot back; and, on a hold-requested signal only, at a conflict waiting on the operator, whose check asks for no runner slot |
| PR reopen (`prreopen:`), explicit review dismissal (`prdismissreview:`), Triage findings (`prtriage:`) | before its stage on the runner |
| merge, resolve, PR create, PR push, recovery answer, add-commit, adjudicate, AC-amendment derive, docs (`merge:`, `resolve:`, `prcreate:`, `prpush:`, `recovery-answer:`, `addcommit:`, `adjudicate:`, `acamend-derive:`, `docs:`) | before the first stage each puts on the runner -- a merge's in every execution it continues as new, before the merge lock; an interrupted resolve's before its undo; a recovery answer's before its fix is planned -- and past it; a completed resolve's before it dispatches its run continuation (`before continuing its run`), after the resolution or the FIX it scheduled, and again, at a site of its own, each time admission refuses that dispatch for a hold that landed after the check, ready only when not executing (closed); before the next stage it puts on the runner while it holds no slot it asked for there, cancelled at that boundary or started by a build before it, and a merge so before each attempt at its merge lock; and a PR merge or a merge-workflow archive waiting in the merge chute, on a hold-requested signal or at its grant, out of the queue (`queued for the merge chute`) once it has withdrawn -- a direct merge, and a PR merge that entered the chute under a build before this boundary, does not withdraw: it waits for its grant or its cancellation, and a plain restart does not reach readiness while one is queued |
| mergelock, discovery, detect, plan split, describe | none: ready only when not executing (closed) |

How a hold is stored and released, how admission is kept race-free, how a
workflow checks for a hold at a boundary, how readiness is decided, the
restart commands and the known gaps are in
[Restart Holds And Action Availability](docs/ARCHITECTURE.md#restart-holds-and-action-availability).

**Waiting for a runner.** A run that puts work on its workstream's runner waits
at its boundary until that runner is connected on the server's version. There is
no deadline: the story reads `waiting`, never failed, and resumes when the runner
reconnects; no other runner's work waits for it. Go (`hashd run`) does not start a
run that waits for its runner (409 `dispatch.run.waiting_for_runner`). Moving the
story to a runner that is back (`hashd story runner set`) resumes it; a story at
`rebasing` is not moved.

**Waiting for a runner slot.** A runner runs ordinary work only while its active
load is below its capacity (`runners.capacity.<runner-id>`, at least 1, 4 when
unset). Work that would start on a full runner is dispatched and waits at its
boundary in that runner's queue, reading `waiting` with the reason "waiting for
runner <name> (<active>/<capacity>)". That is a waiting state, never an error,
and has no deadline. The queue has two tiers: work that has held a slot under its
current placement goes ahead of new placements, and within a tier the
further-along story goes first, by stage group, then plan progress, then waiting
time. The holder of a project's merge lock is admitted at once whatever the load,
so a runner can be above its capacity by that much. PR create, PR push and PR
reopen run no agent and take a one-at-a-time turn of their own on each runner,
outside ordinary capacity: one of them is active per runner, across every project
placed there, whatever the load, and it is counted in the load the runner reports
(5/4 on a full runner) without holding back ordinary work. Another waits, in the
order it began waiting, reading `waiting` with the reason "waiting for another
pull request operation on runner <name>".

**Waits free the slot.** A story waiting for a person, for the forge or for its
turn to merge holds no slot and keeps its runner and its worktree. When the wait
clears, its run asks for a slot again and, on a full runner, waits in the queue
ahead of new placements. A restart hold and the wait for a runner to come back
are not waits of the story's own: a run they hold keeps its slot. Lowering a
runner's capacity below its load stops nothing: running work finishes, and
nothing new starts there until the load is below the new capacity.

Go (`hashd run`) on work queued for a slot starts nothing new and answers that
the work is queued on its runner.

How admission, the queue, the reads and the releases work is in
[Restart Holds And Action Availability](docs/ARCHITECTURE.md#runner-waits-and-runner-slots).

**Workstream pauses.** A pause is a request to the execution holding the story's workstream: its run or its merge. `hashd workstream pause <id>` (`POST /workstreams/{id}/pause`) reads, inside the project lifecycle lock Go takes, which execution holds the workstream's execution claim. Where it is a run or a merge -- a run queued for its slot included -- the pause writes a `workstream_pause` naming the workstream and that execution's claim, records `workstream_pause_requested`, asks that execution to check its holds, and answers "Pause requested: the run stops at its next stop point." A workstream has at most one request; a repeat while it stands returns it and asks again. Where nothing holds the workstream -- a run parked at the human gate included -- the answer is "Already paused.", which is not an error, and nothing is written. Other work holding the workstream, such as a rebase, has no stop point: the pause is refused with "<work> is not paused: it finishes or is cancelled", and nothing is written. The request refuses nothing: every verb, read and admission goes on as without it, and it adds no stage, trigger, transition or runtime status. It covers only the boundary checks marked as stop points (**Stopping at a seam**, below), and only its own execution's: those of the workflow that held the claim, or of a cycle of it, while that claim still holds the workstream. At the first one that execution reaches, it stops and settles the request, and the story then waits for a person. Joined and unmarked checks, and checks from a protocol older than the marks, are not covered.

Use `hashd story runner set <story> <runner>` when nothing on the story is running or settling. A run waiting for its first runner slot is withdrawn and ended. If its slot was granted first, the move refuses. A review or agent-stop gate holding unpublished work asks for consent naming the microcommit, ends its waiting run and retires the decision. Go redoes that microcommit on the destination. Published work and its gate remain. Running work, a pending question or a decision being delivered refuse the move, as do rebasing, resolving, merging and finished stories.

On a connected, unfenced runner the move removes the old checkout, story branch and stage records before changing placement. A teardown failure refuses the move. Retained test consoles remain as evidence. An offline or revoked runner, or a placement fenced by `--no-drain`, keeps its files and the move warns where they remain. The fence applies even if the runner reconnects or regains access. The destination rebuilds from the published branch, or the recorded base when origin has no branch and no microcommit is complete. Saved human edits, restart holds and an open worktree reset still refuse the move. The placement epoch retires any pause seam left by the old run.

The `pause` row in the workstream's `available_actions` is offered wherever the server can hold a pause; a standing request withholds no row. A server with no system database withholds only the pause row: nothing can be requested there.

A standing request is served on the workstream's reads (`workstream_pause` on the detail read and the snapshot) with its holder, reason, time and `status_text`, while its execution holds the workstream and the story reads `running` or `waiting`.

A request is settled -- removed, and `workstream_pause_released` recorded with what ended it (`ended_by`) -- when its run or merge stops at a stop point (`stop`), and when a new pause replaces a request whose execution no longer holds the workstream (`end`). A request whose execution ended another way, by a failure or at the end of the work, stops nothing: no later execution honours it and the reads no longer show it. A request applies to the run while it runs. When the run reaches a review gate the request no longer applies and is not shown, and the gate's decision goes on: the decision takes the workstream's claim afresh. Arriving at a human gate does not settle a request. Nothing else ends it: no verb, restart release, housekeeping tick, timer or lease.

A pause is not permission to skip a review: changed material that had been reviewed returns through the applicable tests and review like any other change.

**Stopping at a seam.** A pause is a request. An edge of a step table marked `park` is where the run stops for it instead of being held; the mark's value is the step the next run enters at (`true` is the edge's destination). In the implementing table: the start of a cycle (`"preflight"`, no entry: Go is the ordinary run); implement -> test and implement -> lint (their destination); test -> review and every edge into a judge from test or a re-run (`"test"`: Go repeats the test); review -> implement (its destination: the entered implement is handed the stopped cycle's last review). The fix loop back to implement, implement's objection to the review judge and review -> qa_gate -> commit carry no mark and are never stopped. At such a boundary (on a history past `pause-stops-at-seam`) the check answers Stop naming the request; the cycle records the run as `stopped`, with the micro-commit and the next step in its result (`stop_position`), settles the request -- removes it, now that it is honoured (released, ended by `stop`) -- and releases its claim and slot as at any end. Nothing waits. The story is then stopped and waits for a person, its Go row noting where it stopped. Go is an ordinary run: when select picks the stopped micro-commit, the cycle takes the entry edge from the clarification check (`resume_stop_*`) and enters at the recorded step on the checkout as it is, with no implementer call past implement; a hand edit made while stopped is part of what the step sees. The stop holds only while the workstream has not moved: a replan or reset (command generation), a move (placement) or a skip (the commit marked done) leaves Go on the ordinary path. Counters and in-cycle history start again, as on any Go. The run's own boundaries outside the step tables are marked in `server/internal/fsm/boundaries.json`, by site key with numbers as `#`: before provisioning, between micro-commit cycles, the human gate's auto-continue, before the merge gate (and its republished and reverified re-entries) and between the merge gate and final review are `stop` -- on a history past `pause-stops-outer` the run ends there through the close a cancellation there takes, with `stopped` in place of cancelled: its claim released, the request settled, its row recorded as stopped (written when no cycle has written one) and its closing `run_complete` recorded, and Go is the ordinary run (between the gate and final review it repeats the gate); before continue-as-new is `joined`. A merge that has not started stops the same way at `merge-start` and `merge-chute-queued:#` (on a history past `pause-stops-merge`): the queued merge has already left the chute, handed its admission back and given its slot back, as a held one does, and instead of waiting it ends, its merge stop saying a pause stopped it and the request settled; a direct merge waiting at its grant ends there and gives its place back. Go is the ordinary Merge. A started merge and its locked section are not marked. A family marked `waiting` (the PR watch) has nothing to stop: a pause neither covers its checks nor waits on it (the restart hold still covers it). A site the table does not name is not covered.

#### Human edits

A human may change files in the workstream's own worktree while nothing runs
on the story. Three writes are rows of the workstream table, offered where
`edit_commit` is: all need `no_active_work`, and discard and commit need
`has_saved_edits`. No pause is involved. The story's owner may write; the
branch and each file's version the page was read at refuse a stale page. A
Save holds the story's execution claim for its write, so a Go started since
its row was read is refused, and a Go after it is refused by the saved edit.

A **save** replaces one file's content and records what it replaced. A
**discard** puts back the content from before the first save of each path
in the batch -- the agent's uncommitted work included, since that is
what the human displaced. A **commit** keeps the saved batch instead, as a
commit on the workstream's branch. None of the three runs anything else, and
only the commit runs git. A batch is keyed by `batch_id`, minted at its first
Save.

While any saved edit stands, the workstream's execution is refused: content a
human wrote is content no review graded, so resuming over it would let an agent
build on it and a review round grade it as the agent's own. Every row but the
editor's is withheld, and admission refuses the story's work, until the batch
is committed or discarded.

The two ways out are a discard or a commit. A discard refuses any path
something else changed since its save, rather than overwriting it, and
recognises a file already holding its pre-save content as restored -- so a
partly applied discard is recoverable rather than wedged.

A commit is **explicit and path-scoped**. It commits the selected files WHOLE
from the worktree, so work that was already in those same files is committed
too -- the preview says so per path, splitting the human's delta from the one
carried along, and the commit message keeps that split. Every other path, and
anything staged in it, is untouched: there is no `git add`. It marks no planned
micro-commit done, pushes nothing, opens nothing and starts nothing --
committing is not continuing.

It runs only on a batch an operator has been shown. The commit hands back both
the paths and the preview's own token, and is refused if either has moved: a
batch that grew or shrank, or a HEAD, index or carried-work split that is no
longer what the preview reported. Confirming path names alone would not confirm
the attribution, because a hand-made commit or a `git add` changes what the
commit carries without changing a single saved byte. A path that has changed
since its save is refused outright.

A retry recognises a commit it already made by the commit's record, never by
matching content -- matching bytes prove only that bytes match -- and never by
its message. The commit is recorded as an intent before it is made, keyed by
the batch's key and the exact batch, so a later batch saving the same content
cannot be told its work has already landed. An intent an attempt
left open is settled from git by its exact parents and tree. A match is checked
against the branch before it is acted on, because acting on it is what lifts
the guard. So a failure between the commit and its bookkeeping is finished
rather than repeated, and evidence that cannot be read refuses rather than
becoming an answer. A batch no intent names whose commit would leave HEAD's
tree unchanged, content and file modes alike -- committed before commits were
recorded this way -- has nothing left to commit, and its bookkeeping finishes
without a commit or a record.

The commit is **managed work**, not a request handler: the endpoint dispatches
it and it runs as its own execution, visible to `/inflight` and to restart
while the repository's hooks run. A client may wait for the SHA, but the wait
does not own the operation -- it finishes whether or not anyone is waiting, and
a wait that ends says so rather than reporting an outcome. It does not run its
hooks again on the platform's schedule: hooks are not idempotent, so a lost
attempt is resolved by asking git what landed, never by repeating it. While
that question is open the saved edits stay saved and the workstream stays
refused.

### Activities

Each stage executes as a Temporal activity with a stage-derived `StartToCloseTimeout`, a heartbeat, and a `RetryPolicy` for observability and retry (see **Automatic Transient Failure Retries** below and **Timeouts** in the Workstream State Model).

A fenced runner stage may retain an unknown outcome while its execution is
settled. Settlement records cleanup separately; it never makes a stage succeed,
consumes a result, or authorizes replay. The original runner journals custody
before requesting start and saves the start receipt before workspace work.
After the invocation joins and all cleanup and repository exclusions finish,
its saved observation travels on ordinary check-in until durably acknowledged.
Settlement is history: it is recorded and read, and gates no listing, move or placement.
Temporary contention on a shared repository exclusion defers delivery to the
next check-in; it does not turn completed cleanup into a permanent failure.

Unavailable platform identity is recorded before start and never blocks ordinary
execution. If a later restart cannot establish the original identity, the
Diagnostic names the missing proof and requires reviewed operator recovery.

After a crash without saved cleanup, automatic settlement requires the original
authenticated runner, matching machine and journal filesystem identities,
every original repository exclusion intact and free, and either a different
kernel boot ID or, on the same boot, a later runner process that killed the
attempt's systemd user scope units recorded at start. Missing proof, changed
state, cleanup errors, or a same-boot process death whose launches ran without
scopes leave the attempt unsettled with a Diagnostic. A new runner ID, absent PID, or free
lock alone proves nothing. An attempt without custody is never settled by its
runner; it stops being listed once it is fenced or its story is moved or closed.

Runner work stays with its runner until the runner returns or its story is
moved or closed. A story with a Run in flight on that runner records the
outage in its history: a `runner_unreachable` row when the runner's last event
stream ends, unless the server is shutting down, and a `runner_returned` row
when a stream opens again, also after a server restart; a return row that
fails to write is retried on the runner's next attach. Whether the Run was
in flight is decided once per loss, without waiting for the engine's
visibility to catch up, so a Run that was replaced before the check, never
claimed the story and is not yet listed in visibility records neither row.
By default, a change to the runner's access drains placed
work rather than fencing it: access decides only new placements, so work
queued or running on the runner, and the resumed, retried and recovered
stages that follow it, start, call their stages, are answered credentials and
have their results accepted there while they carry the workstream's current
placement epoch and its owner and the work was not closed under that placement:
a stage that merges the work completes, and the archive after it and the
recovery of either continue there, while work reopened after a close on the
same placement continues nothing. An explicit `--no-drain` access change
instead ends continuation for every non-closed placed workstream that the
resulting access refuses: the fence commits atomically with the access change
for that runner and placement epoch so `AuthorizeRunnerAssignment` refuses the
placement without needing anything from the runner, cancels its run, records a
`RunnerScopeRefused` Diagnostic offering Move, and keeps the story and its work
until moved (which advances the epoch and ends the fence). The work's owner
must still be able to work on its project, and the runner's credential, its
owner's standing and Team still apply. A move or a new placement after that is
admitted by the access as it now reads. There is no fencing on disconnect: when a runner's event stream
ends, by detach or by missed heartbeats, its offered and started attempts keep
their phase, and only a stop or cancel, the owning stage's own deadline, a later
generation, a move or a close fences one. A Run's stage keeps running on the
runner through the outage; merges outside a Run and the planning sections keep
their documented stop on runner loss. A close fences on the attempt records:
once its executions are confirmed closed, and before the workstream is closed,
it supersedes every offered attempt of the workstream on every runner and closes
every started one with its outcome unknown; a result already recorded stands.
A fence that cannot be written refuses the close. An offer of a cancelled
execution that is published only after that fence reads the cancellation once
published and supersedes itself. A returning runner gets its listing
from the connect snapshot and check-in and delivers the results it holds through
the ordinary result path. The listing follows the current placement: it holds
attempts with no result, offered or authorized to start, placed on that runner
at the attempt's own placement epoch, whatever the workstream's stage. A close
withdraws the work by fencing its earlier attempts, so a teardown offered after
the close is listed. A runner stops any attempt it runs that is not listed, so a
move or close withdraws the work at the old runner's next check-in or
`runner_changed` wakeup.

A run's wait for a runner stage ends in one of these ways: the runner's
accepted result; a refused result, on the reason recorded with it; a runner
that settled the stopped attempt without a result, which resumes the stage as
its next attempt; a closed attempt or ended observation, as `completion was not
reported; outcome unknown`; and the stage's own deadline. When the original
whole-stage assignment deadline expires before a result arrives, the failure
leads with the affected stage and enforced limit, keeping its governing setting,
derivation, allowances and recovery guidance. Network and forge operations retain
their composite remote-call, workflow-floor, backoff and healing allowances and
the owning operation's recovery. QA verification names its own stage while retaining
final review's governing budget. Unknown effects already performed
are stated separately, beside the last reported step (or that none was reported),
a disconnection observed at expiry and the runner's stop acknowledgement. The
server requests one stop for that bound assignment using the short
record-activity limit; it never extends the assignment's execution deadline.
A successful planning close does not join the runner process, and an offline
amendment-derivation close also obtains no stop acknowledgement; both retain
the unacknowledged-stop warning. Without acknowledgement the report warns that earlier work may still be running
and retrying could overlap it. Existing settlement and retry eligibility still
apply. A final reported result or failure takes precedence; failed reads, missing
records, closed attempts and ended observations keep their distinct endings.
The merge gate retains its timeout report and version marker; recorded
non-gate histories retain their command sequence through `whole-stage-expiry-stop`.
One more ending applies
to a run's stages, in its cycles and in its outer leg such as provisioning:
the server's store has no record of the attempt the stage waits for (its
command cursor row is missing). The wait ends failed at once when a read finds
that, or at the stage's deadline when nothing told the server, with one
Diagnostic, `Runner <stage> on <runner> has no assignment record on the server`,
and the run-retry next step. The stage
is not read again and not attempted again. The run is recorded failed with that
reason (its run row, `run_failed` and the standing failure), and its claim is
released. An attempt reserved
but not yet offered (its cursor row present, its assignment not) still reads as
pending, and a store that cannot be read is a failed read. Story operations and
commands keep the failed read, and so does a stage with no deadline.

### Competing workstream executions

A conditional write on the workstream acquires one execution claim before a
work-producing flow is dispatched. A concurrent run, add-commit, merge,
resolve, rebase, reset or replan is refused with the operation already in
flight and a next step; it is not queued. Passive PR watches, a run parked at
human review, and the owner's child workflows and continuations remain allowed.
Offered actions use the same refusal. Cancelling an owner is not competing work. Once
a claim names its run, a story is busy only while that execution is open: hashd
asks about that exact workflow run and its continuations, never the latest run
of a workflow id that another story's work may share.

An operation that reaches its end clears its own claim as its last step, after
its outcome writes and its runner slot release (`execution-claim-clear`). The
clear compares the stored claim and names the operation's execution and its
chain of continuations, so it never removes a claim a later operation on the
story holds, one the operation handed on, one whose request is still working,
or a resolve's kept for its undo. An operation that never reaches its last step
reads as over by that exact execution.

When one operation continues as another on the same story with no person in
between (a recovery answer, an acceptance-criteria amendment, a resolve, a
reopened PR or a merge continuing as a run, among others), the claim passes to
the successor before it starts, and the story's runner slot with it (**Waits
free the slot**). The story stays held, and no other verb is accepted in
between.

A failed add-commit records its Diagnostic as a durable `operation_result` and
closes its outstanding `plan_add` stage. Housekeeping fails a run that reaches
no first substage within the dispatch/settlement allowance
(`dispatchCancelBudget`, `deadline.APIFailsafe`). It checks progress and fences
late commands in one transaction, records the failure, and closes the exact
engine execution before clearing its claim. An intentional hold spends none
of that startup allowance; normal stage deadlines apply after the first entry.

### Deadline inventory

Operational timer values live in `server/internal/config/defaults.yaml` and use the existing system/project overrides. Zero or NA disables an elapsed timer; it never selects a numeric Go default.

Native Temporal activities require a positive elapsed limit and use `timeouts.workflow_ceiling` when their stage timeout is zero. Whole-stage runner processes do not inherit that ceiling: zero carries no deadline. Runner liveness, heartbeats, custody and workflow-liveness checks remain. Timeout Diagnostics identify the setting that actually stopped the operation.

This registry lists the bounds used in operator-facing timeout reports. The complete operational timer declarations, including cadences and cleanup waits, are in the default file. Reports give the value resolved for that execution. "The setting" means exactly that setting's value, where zero turns the limit off.

Runner offers wait `timeouts.workflow.runner_start_ack` (shipped: 5 seconds) for a committed start receipt. An unanswered offer is re-sent three times with the same assignment and generation, then closed without starting; the Diagnostic names the runner, story, offer count and elapsed time. Zero or NA disables this acknowledgment window. Every stage — initial provision included — stays on its story's assigned runner. A lost start response is retried with the saved nonce; a receipt-bearing execution is never relaunched.

Optional background Network access name discovery (`networkaccess.Detect`) shares `deadline.APIFailsafe`; no retries, no startup wait, and unavailable names leave local interface addresses intact.

The wait for a runner slot has no bound (Restart holds, the wait for a runner slot): a run queued on its runner waits until the runner admits it, with no timer or setting of its own, and its slot's release rides the writer of each wait that frees it, the run's exit and the housekeeping sweep below.

| Bound | Value or derivation | Setting | Reported by |
| --- | --- | --- | --- |
| `workflow_ceiling` | The configured ceiling required by native Temporal activities when their own stage timeout is zero; also the merge-lock child lifetime. It is not copied into an unlimited whole-stage runner process. | `timeouts.workflow_ceiling` | The timeout Diagnostic and the failure record. |
| `workflow_record` | The configured bound for short server record and receipt activities. | `timeouts.workflow.record` | The timeout Diagnostic and the failure record. |
| `workflow_network_stage` | The configured outer budget for network workflow legs; derived multi-call budgets include their configured network limits. | `timeouts.workflow.network_stage` | The timeout Diagnostic and the failure record. |
| `workflow_provision` | A separate configurable whole provisioning-stage budget, shared by clone and checkout preparation, setup, baseline testing and indexing; shipped at 5400s for a 2400s baseline, a 30-minute clone and preparation headroom. Clone limits remain independent. When the run's begin finds that the baseline check would run the target repository's setup command and `test_timeout` is positive, a finite provisioning bound adds `test_timeout` once for it, and its expiry reports the derivation. Zero or NA keeps provisioning unlimited, including with setup. | `timeouts.workflow.provision` | The timeout Diagnostic and the failure record. |
| `review_floor` | The configured minimum for positive review and final-review timeouts. A zero stage timeout stays zero. | `timeouts.review_floor` | The timeout Diagnostic and the failure record. |
| `runner_connect_grant` | The setting. | `timeouts.identity.join_lifetime` | `runner.connect.refused` on `POST /auth/session`; create a new link with `hashd runner add` |
| `run_token` | The resolved stage budget across its attempt ladder, configured retry allowance and orphan margin. Zero disables elapsed expiry; normal completion still revokes the token. | `stages.<name>.timeout` | the run's chain: a call with the token past its expiry answers 401 (`auth.run_token_ended`) |
| `agent_stage` | An explicit per-stage timeout in the shipped file, overridden by system and project settings. No numeric Go default; zero and NA disable the agent timer. | `stages.<name>.timeout` | the agent subprocess kill: `agents.RunStageWithOptions` stops the process at the stage's bound and `agents.timeoutKillClassification` describes it |
| `runner_stage` | The named runner-substage timeout; config resolves to test_timeout. Zero or NA disables elapsed-age housekeeping for that substage. `acquire_lock`'s applies only to an orphaned stamp for new-rule FIFO attempts. | `runner_stages.<name>.timeout` | the commit stage enforcing its recorded budget, and the housekeeping sweep as the base its threshold builds on |
| `pr_merge_mergeability_wait` | 10 s between reads, at most 4 min from the wait's start, inside the held merge lock; each read re-records the pr_merge stamp before it starts and on the timeouts.workflow.heartbeat_interval cadence while it runs, so runner_stages.pr_merge.timeout (300 s) never elapses between stamps, and 4 min fits well inside the MergeApprovedLocked StartToClose | not configurable | the merge's progress narration while waiting, and its blocked operation_result notice after 4 min |
| `activity_start_to_close` | Positive stage budgets plus configured runtime headroom, review floor and browser preparation where applicable; the test leg of a repository with a setup command adds a positive `test_timeout` for each of its up to three setup runs, the committed-breakage probe once, the runner's merge gate once for each of a fast check and the full command it falls back to or that runs in its place and each outstanding required test check, twice more for the judge-requested re-run and base comparison of each of those commands that fails, and once for the required check an automatic FIX leaves; the locked merge body and the resolve attempt twice for each of the fast check, its full fallback and each outstanding required test check, since the approved-PR chute repeats a failing command; and the resolve recovery's base comparison once. Native Temporal activities use timeouts.workflow_ceiling at zero; whole-stage runner processes keep zero and wait on existing completion and liveness signals. | `timeouts.workflow_ceiling` / `timeouts.review_floor` / `stages.<name>.timeout` / `runner_stages.<name>.timeout` / `git.network_timeout` / `test_timeout` / `not configurable` (historical literal budgets only) | Temporal expiring the activity, or the original whole-stage assignment deadline expiring without a reported result: the stage and actual enforced limit lead, with the setting, derivation, allowances, last step or its absence, observed disconnection and stop acknowledgement; effects already performed remain unknown and an unacknowledged stop warns of overlap on retry. One bounded stop requests cleanup without renewing execution; operation-specific recovery (including unconfirmed PR publication) remains. Internal agent, build and test timeouts remain their own reported outcomes. |
| `heartbeat` | The configured native activity heartbeat window; this detects a worker that stopped heartbeating, not a live stage that ran a long time. | `timeouts.workflow.heartbeat` | heartbeat loss |
| `housekeeping_sweep` | Only positive configured stage budgets are eligible for elapsed-age reaping. The configured orphan margin applies where the stage requires it, including `baseline_tests`. Its shipped `config` timeout resolves to `test_timeout`; zero disables elapsed-age reaping, and explicit runner-stage overrides remain authoritative. A `baseline_tests` stamp whose entry selected a setup command adds a positive `test_timeout` once for it, and a `test` stamp whose repository has a setup command adds it three times, once for each setup run the stage may make; a `pre_merge_tests` or `post_rebase_test` stamp adds it for each setup run one merge-side verification may make (the fast check, its full fallback and each outstanding required test check, each twice since the approved-PR chute repeats a failing command), a `merge_gate` stamp for each its gate dispatch may make (as its activity limit counts them) and a `merge_gate_rerun` stamp once. Independent owner and workflow-liveness checks still run. A new-rule FIFO `acquire_lock` stamp is reaped on age only when orphaned: while its `merge:{project}:{ws}` execution runs, or cannot be read, it is left for the next sweep. | `stages.<name>.timeout` / `runner_stages.<name>.timeout` / `test_timeout` / `git.network_timeout` | the housekeeping sweep marking an orphaned stamp failed; on workflow liveness alone, with no elapsed age, the same sweep releases the runner slot, or queue entry, of a workstream with no open run of a family that takes one (Restart holds, the wait for a runner slot) |
| Sign-in refresh activity | One attempt per scheduled housekeeping tick, before project discovery; shares the cleanup activity budget. | `timeouts.workflow.cleanup` | An activity failure or timeout increments housekeeping errors and leaves refresh incomplete; server-owned infrastructure and delivery failures use independent refresh health. Cleanup and project sweeps continue; the next tick retries. |
| `git_remote` | The setting. | `git.network_timeout` | remote git operations (`gitnet.KillDiagnostic`), but a repository's first clone, which has the two bounds below |
| `git_clone` | The setting. | `git.clone_timeout` | the clone, as `runner.workspace.clone_ceiling` (`project.add.clone_ceiling` for the CLI's) with its last progress line (`gitnet.RemoteStop`). A runner workspace's clone that provisioning's bound stops first is reported by provisioning's own failure instead: the provision stage records `workspace_clone_started` just before the clone and `workspace_clone_finished` as soon as it returns, each naming its run, and the failure of a provisioning its bound stopped before the runner reported (`runflow.ProvisionExpiryFailure`) says the first clone was stopped by provisioning's bound, not `git.clone_timeout`, with that setting's value; after a clone that completed, the last step provisioning recorded -- a provisioning substage, or `code_map_index_started`, the row it writes before indexing the worktree, which records no substage -- named by everything that step spans until the next record, since a record proves only that its work had begun; otherwise that the outcome is unknown |
| `git_clone_stall` | The setting. | `git.clone_stall_timeout` | the clone, as `runner.workspace.clone_stalled` (`project.add.clone_stalled` for the CLI's) with its last progress line (`gitnet.RemoteStop`) |
| `test_gate` | The setting. | `test_timeout` | the runner's test/baseline gate, plus every merge-gate, rebase, regeneration and conflict-resolution leg that re-runs those same commands; and the merge gate's whole stage when its own deadline (`test_timeout` plus the runtime margin) expires before the runner reports: the run's `merge_gate` failure is the merge gate's timeout, naming `runner_stages.merge_gate.timeout` (the key the dispatch reads; its `config` value takes `test_timeout`), the enforced bound and its derivation (rounded up to whole seconds, and saying so, when a configured part is not), the raise steps for both `test_timeout` and `runner_stages.merge_gate.timeout`, the last step the gate reported (or that it reported none) and whether the runner acknowledged the stop of that stage's process. The deadline is set once per dispatch of the stage and never moves; a gate that already rebased once in a dispatch and finds its target moved again does not rebase in place but ends that dispatch (`target_moved`), and the workflow dispatches the gate stage again, continuing with that rebase, with the whole limit (a prepare phase again as a prepare phase, a verify phase as the whole gate); a judge-requested re-run, an automatic FIX and its re-verification, a heal or regeneration build and a lint-then-suite resume stay inside the dispatch and share its limit, and a history recorded before version `merge-gate-moved-target-run` keeps a single dispatch; a runner that is merely away when the deadline expires is one such expiry (its wait parks until it returns or the deadline ends it), and the lost-runner `outcome unknown` report is kept for a runner that closed its assignment without a complete result, or whose receipt observation ended |
| `detect` | The setting. | `stages.detect.timeout` | the project-add wizard's detect stage kill |
| `dispatch_rpc` | The setting. | `timeouts.api.external_call` | a handler's own refusal, whose next step is `deadline.SidecarHealthNextStep` rather than a raise. The connector host and forge CLI calls that share the value do not report here: a forge call returns that operation's own timeout error. The classification probe reports through the record it decides instead: the story-scoped `operation_result` for the released child, plus the merge system error on the archive path. The staleness probe reports by leaving the story it condemned alone -- on the story row for the sweep, on the board for the restart gate |
| `singleton_section_wait` | New-rule local, pr_approved and archive entry, the run workflow's inline external-merge archive included, has no elapsed limit. Under the `merge-archive-prepare-first` / `run-archive-prepare-first` version pins (selected only with `ArchiveChuteFIFO`), archive SPEC preparation runs outside `mergelock:{project}` and the REQS/SPEC artifact locks before admission (bounded by `timeouts.workflow.merge_body` and `timeouts.workflow.extended_heartbeat`, with `WaitForCancellation`), and the locked section runs the whole archive pass (`ArchivePhaseWhole`), reusing the checkpointed SPEC preparation when valid and regenerating inside the lock on a destination conflict (at most once per destination, stopping deterministically with `documentationConflictedTwice` on a second conflict). Unpinned executions run only the whole archive pass inside the locks. timeouts.workflow.merge_lock_wait applies only to attempts started before the upgrade; archives of executions started before queued archives keep the bound their recorded timer snapshot carries (the retired merge_archive_lock_wait / merge_external_lock_wait, or merge_lock_wait after a merge), and housekeeping uses housekeeping_lock_wait. PM admission can wait without an elapsed limit. There is no single setting for this abstract registry row. | `not configurable` (no single hashd-owned setting) | Housekeeping warns, increments its error count and skips that project's sweep for the tick. Pre-FIFO merge attempts and historical bounded archives record a `merge_busy` stop identifying whether merge or archive is outstanding |
| `singleton_section_body` | The caller uses timeouts.workflow.planning_body, housekeeping_body or workflow_ceiling as appropriate (and `timeouts.workflow.merge_body` for the archive's unlocked `prepare` pass and locked whole pass). Zero body budgets omit the child lifetime. There is no single setting for this abstract registry row. | `not configurable` (no single hashd-owned setting) | The child timeout propagates to its caller. Planning attempts ownership-revoking compensation; housekeeping warns and increments its error count; merge callers propagate the section error. Existing ownership and physical-write fences remain necessary |
| `agent_probe_interval` | The setting. | `timeouts.agentprobe.probe_interval` | `agents.runStageSubprocessWithBinaryProbe`, `preflight.probeAgentBinaries`; successful recovery records `agent_retry` / `binary_unavailable` |
| `agent_probe_window` | The setting. | `timeouts.agentprobe.probe_window` | Runner retries failed starts only; preflight shares PATH checks across agents using the same binary. A credential check the leg has no room for is deferred to launch (`preflight.checkAssignedAgentsHealthy`) |
| `dependency_handoff` | The setting. | `timeouts.mergeflow.dependency_handoff_budget` | the archive's post-merge handoff, as the durable system error recorded against the merged workstream; children the expired walk did not reach stay `pending` and the planning reconcile releases them |
| `dispatch_failure_record` | The setting. | `timeouts.storydeps.dispatch_failure_record_budget` | the records themselves -- the child's `draft_failed` fields for a proven refusal, and the story-scoped `operation_result` `hashd show STORY-x` reads for a dispatch whose outcome is unconfirmed |
| `plan_reconcile` | The setting. | `timeouts.api.plan_reconcile_budget` | the route's own response: it returns its base counts and whatever clauses apply, rather than the client timeout with neither that an unbounded pass produced. Children and claims the expired pass did not reach are left where they were, for the next pass, and the response says the budget ran out rather than naming rows it never examined as failures |
| `requirements_lock_wait` | The setting. | `timeouts.pm.story_result_requirements_lock_wait` | the result's own record, when the bound runs out or the wait is stopped with the lock held: a story-scoped `operation_result` (`planning` or `edit`, `failed`) titled "The project-wide REQS lock is still held", with the lock's acquire error as its explanation and the recovery command as its help. The story keeps its owner and `content_applying`, and edit feedback is kept as a `requirements_locked` dropped edit |
| `requirements_lock_poll` | The setting. | `timeouts.pm.requirements_lock_poll` | nothing of its own: each look lands the result, waits again, or records a lock it could not check, and expiry reports under `requirements_lock_wait` |
| `runner_head_observation` | The setting. | `timeouts.api.runner_head_observation` | the read's own answer for an unreadable branch (`dispatch.merge.branch_unreadable` on the merge row and route); for the setup ask of `hashd doctor` and `hashd runner show`, which waits this long for a connected runner's fresh setup observation, nothing of its own: the read shows the runner's last stored setup report |
| `runner_heartbeat_interval` | The configured interval for the runner check-in and machine observations. | `timeouts.runnerconnect.heartbeat_interval` | existing `runner_changed` health observation and Fleet refresh |
| `runner_agent_tools_interval` | The runner's own configured wait, from its connection, before it observes its setup again (6 hours shipped); the next heartbeat check-in carries the whole setup report, agent-tool facts included. Zero observes only at connect. `hashd doctor` and `hashd runner show` also ask a connected runner to observe at once, waiting at most `timeouts.api.runner_head_observation` for that check-in. | `timeouts.runnerconnect.agent_tools_interval` | nothing of its own: the check-in replaces the stored setup report and publishes the `runner_changed` for `hashd runner show` and Fleet |
| `runner_heartbeat_timeout` | The server serves `Hashd-Runner-Heartbeat-Interval` and `Hashd-Runner-Heartbeat-Misses` for each connection. Both peers use interval × (allowed misses + 1), giving the last beat a full interval to answer (240s by default). Zero interval or zero misses removes this elapsed liveness window; explicit stream closure still disconnects. | `timeouts.runnerconnect.heartbeat_misses`, `timeouts.runnerconnect.heartbeat_interval` | existing `runner_connection_changed` offline fact; placement and Fleet read the same live-stream registry |
| `agent_sign_in` | The setting. | `timeouts.agent_sign_in` | Fleet sign-in Diagnostic: sign-in timed out after 5 minutes; press Sign in again |
| `external_service_check` | One quick check of an outside service over the network, from the setting. It bounds runner setup's check of the hosts an agent declares (`agents.CheckHosts`) and the stage preflight's check of the address a stage's environment sends its agent to (`agents.CheckStageEndpoint`). | `timeouts.external_service_check` | the host it could not reach, with why, in runner setup's `agent_network` detail and warning; the stage preflight's `agent.<name>.endpoint_unreachable` refusal |
| `local_check` | One quick check on this machine, from the setting. It bounds each local git read of doctor, project detection and the git identity reader (solo owner setup included), the forge CLIs' `--version`, the Docker check for a Testcontainers repository, the CLI doctor's version reads, the restart's `/health` read of a port's holder, the system doctor's and the Watch preflight's local sidecar connect, and the Watch preflight's `/health` read. | `timeouts.local_check` | each call site's own result when it runs out, unchanged: the doctor line or Diagnostic it already gives, an absent detected fact, an empty identity value, the forge CLI's timeout error, the Docker-unreachable Diagnostic, an unrecognised port holder, a refused Watch |
| `agent_tool_install` | The setting; zero leaves only the native Temporal ceiling. It bounds only the installer's run of an agent-tool update (`agenttool:{runner}:{agent}`): the wait for the runner's running stages before it has no timeout of its own, so it is bounded by those stages' own deadlines, and a running stage with a zero timeout leaves it without an elapsed deadline. | `timeouts.agent_tool_install` | the update's outcome on the runner's tool (`hashd runner show`): the bound's Diagnostic, `deadline.agent_tool_install`, naming the setting (with a zero setting, the ceiling's expiry is the run's own failure, naming no setting); the runner kills the installer's process group and releases its hold |
| `pr_watch_interval_active` | The setting. | `pr.watch.interval_active` | nothing of its own: each poll records `pr_watch.last_poll_at` and `next_poll_at`, which the workstream reads serve |
| `pr_watch_interval_idle` | The setting. | `pr.watch.interval_idle` | nothing of its own, as above |
| `pr_watch_max_age` | The setting. | `pr.watch.max_age` | the notice, a standing `pr_watch` operation result with condition `stopped_idle`, and `pr_watch.stopped_at` / `stop_reason` |
| `device_code_wait` | The provider-returned device-code expiry plus configured runtime headroom. The provider owns the expiry; hashd does not replace it. | `not configurable` (no single hashd-owned setting) | the sign-in's failure record on the credential key, written by the sign-in workflow and read through the key's sign-in status, which tells its person to sign in again |

### Runner transfer bound

The runner transfer bound is a size bound, not a deadline, so it has no row in the deadline registry (`server/internal/deadline/registry.go`) or in the table above.

`runnerTransferBound` is one operator value, in bytes, that bounds the agent transfers between a runner and the server, and nothing else. The operator decided its value on 2026-10-22: **128 MiB (134217728 bytes)**. It is **not yet wired as an operator setting**: only tests set it, so in production it is 0 and every covered transfer is refused. No default is assumed: unset means refused, never unbounded.

Covered, all moved together by one value:

- **Agent record delivery** (runner to server): one agent invocation's transcript and attempt facts.
- **Agent assignment offer** (server to runner): the JSON-encoded stage input, including the server-rendered prompt.
- **Agent evidence input slots** (server to runner): each evidence file the stage grants its agent to read.
- **Agent result body** (runner to server): the agent stage result.

Not covered, each with its own limit:

- **Non-agent results** (command, commit, workspace): `runnerResultMaxBodyBytes`, 1 MiB.
- **Artifacts** (bundles, source manifests and changes, stdout, reports): the per-slot `MaxBytes` the server chooses at offer time, at most `types.MaxArtifactBytes`, 2 GiB.
- **Live output appends**: no limit of their own; appends are bounded cumulatively by the stdout slot's `MaxBytes`, and over it the append gets a 413 and nothing of it is kept.
- **Runner collector in-memory transcript retention**: unbounded; bounding it is an activation prerequisite.

What each covered transfer does when it is over the bound, and which transfers the bound does not cover, are in [Runner transfer bound](docs/ARCHITECTURE.md#runner-transfer-bound); the enforcing code is `server/internal/api/runner_agent_records.go`, `runner_artifacts.go` and `server/internal/runnerassign/store.go`.

---

## Retry Limits

### Business Logic Retries

| Stage | Max Retries | On Exhaust |
|-------|-------------|------------|
| Implement/Test/Review loop | 5 | HITL |
| Final Review (`hashd review`) | Same as implement loop | Auto-retry last commit with feedback |
| Merge conflict resolution | 3 | HITL |
| PR auto-rebase | 3 | HITL |

### Automatic Transient Failure Retries

Agent transport retries happen within one attempt. Workflow activities retry
infrastructure failures only where replay is crash-safe and a retry budget
remains; agent outcomes do not become infrastructure retries. Review's
outcome-shaped errors carry a non-retryable marker. Breakdown, partial breakdown,
merge-gate/concerns, single-activity mutations and commit keep their one-shot
boundary. These retries are separate from the business-logic attempt limits.

Cancellation preserves its cause: worker/heartbeat/persistence interruption can
retry eligible activities; an operator-requested cancellation is terminal and
must not restart the work. The implementer resumes its saved session on a
crash retry. A planner infrastructure rerun (`pm_refine` / `pm_edit` /
`pm_criterion_return`) resumes the killed run's own registered session ID. Discovery recovery is
operator-initiated through `hashd plan discover --resume`, using
`pm_discovery_resume` only for the latest failed or killed run's recorded
session. Both paths fall back cold once with a warning on `session_not_found`.
Other eligible stages rerun fresh. An interrupted one-shot partial
breakdown fails, preserving work for explicit retry. A genuine judge outcome
that cannot settle follows the human-decision path; a deadline instead fails
the run with stage/micro-commit context. Git pushes are not blanket-retried:
archive may retry once after rebase, and its post-merge dev publish, like `pr create` and `pr push`,
re-runs a push that failed on transport, with backoff, only while the retry still fits
before the activity's deadline; the commit stage remains one-shot.

`pr create` and `pr push` confirm their pinned commit against the live
`refs/heads/<workstream branch>` on origin after a successful push, before
continuing publication or accepting its state transition. A missing, different
or unreadable remote ref leaves publication unconfirmed and records the reason;
it does not resend the successful push. The operator inspects and reconciles
the remote branch before retrying the verb. Successful publication
receipts carry the confirmed SHA, not a later local HEAD or a tracking-ref
guess. This proves presence when observed, not retention after a later branch
rewrite or deletion. The earlier merge gate still completes locally; this
adds no early push and no forge requirement to local-only execution.

Exact activity, heartbeat and cancellation propagation mechanisms are in
[Agent management](docs/AGENT_MANAGEMENT.md#activity-cancellation-and-retry-boundaries).

---

## Resume Behavior

Recovery preserves the worktree and follows the owning workflow's state.
Infrastructure retries of eligible activities replay that activity; implementation
can resume its persisted agent session. A newly dispatched run enters the ordinary
cycle for the next unfinished micro-commit, including implementation; a previous
failure at test or review does not by itself skip implementation on that new run.

A human gate requires its recorded approve/reject decision. Approval at a
review-exhaustion gate proceeds through QA and commit for the reviewed diff;
approval at an agent-stop gate retries implementation. Rejection carries feedback
into the implementation loop. [Retry boundaries](#retry-boundaries) specify the
separate invocation and workflow budgets.

A run held for a restart is not a failed run and none of the rows above apply to it: its workflow is still open, waiting at the boundary it acknowledged. Release resumes it there -- the same stage position, nothing completed repeated. If the release did not reach it, `hashd run` on that workstream delivers the release to that exact run instead of dispatching a new one; while a restart hold still stands, `hashd run` is refused with the hold named (see **Restart holds**).

### Auto-Skip Logic

When the implementer reports `already_done`:

| Uncommitted Changes | Action |
|---------------------|--------|
| **None** | Auto-skip to next micro-commit |
| **Present** | Proceed to test/review (changes ARE the implementation) |

This prevents orphaned changes when a timeout leaves uncommitted work in the worktree.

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

In approved-PR chute verification, including preparation without a new rebase, each configured build, fast, full or required command that exits normally with a nonzero status runs once more immediately through `RunProjectCommand`. The repeat keeps the same checkout, HEAD, argv, environment and fast-check handoff under the existing merge lock and timeout policy. No fetch, rebase, classification, regeneration commit or side-effect restoration occurs between executions. A passing repeat continues verification; two failing exits stop through `FailPostRebaseTest` in `merge_test_failed`, with a structured diagnostic naming the command and both failures. A twice-failing fast check never substitutes the full suite or runs a third time. Both executions retain distinct references, complete console captures and individual outcomes even when the repeat passes; evidence-delivery errors fail explicitly. Cancellation, timeout, credential refusal, signals and launch failures keep their handling and never initiate a repeat. This is local command verification, not a Temporal retry or a restarted preparation.

The server narrows execution reads by workstream and command before decoding evidence.
New failure anchors keep the server's durable execution-order floor; historical
anchors use their corresponding failed execution's insertion order, or the
original failure's server timestamp when available. `repair.created_at` never
dates a later `current_failure`, and runner clocks never establish this order. Chute build and test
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

A FIX bound to a recorded merge-gate repair ruling does not auto-skip when
the worktree is clean: a local environment repair can require no file changes.
It still satisfies any unpaid pinned verification command, review and QA gate. If there
is nothing to commit afterward, the commit stage marks the plan entry done
and records completion without creating a Git commit or commit-chain row.
Ordinary implementation with no changes retains its failure/auto-skip rules.
Full reset, checkpoint reset and replan retire the whole merge-gate repair
record as described under plan regeneration and checkpoint recovery. Other
attempt retirements detach the discarded FIX binding
so a reused ID cannot inherit its ruling; their failure evidence and consumed
repair allowance remain.

An auto-skip records `microcommit_skipped` with actor `system`, stage `implement` and the implementer's reason; `hashd skip` records the same row with actor `operator` and the operator's reason, and nothing when the entry was already done. Skipping the next undone micro-commit over uncommitted work is refused (`skip.uncommitted_changes`) unless `--discard` is given; that saves the work to a new directory `runs/<project>/skipped/<ws>/<commit>-<UTC ns>-<random>/` -- `index.patch` (staged work) and `worktree.patch` (the working files against the index, untracked files included), written with configuration-proof diff flags and proven, in a scratch index, to reproduce both the index and the working files before anything is discarded -- then resets the workstream's own worktree to HEAD; the row names the directory, and `git apply --allow-empty --index index.patch && git apply --allow-empty worktree.patch` restores it. The discard refuses anywhere but the workstream's linked worktree under `worktrees/<project>/` (`skip.worktree_guard`), while an agent invocation is active (`skip.agent_running`), when a submodule holds work (`skip.dirty_submodule`), and when a changed file is under a git filter such as LFS (`skip.filtered_files`). Neither says committed -- see [Milestone rows](#milestone-rows).

---

The skip backup also records its exact HEAD, patch digests and reconstructed
trees in `manifest.json`. When HEAD contains commits beyond the recorded
provisioning base, `base.bundle` carries them; that base is an explicit
receiver prerequisite. An unavailable or non-ancestor base produces a
full-history bundle and a recorded fallback reason. Git verifies the bundle,
and backup files and directory entries are synced before discard. This does
not publish a branch, accept a remote stage or automatically restore a
worktree. See [Source checkpoints](docs/ARCHITECTURE.md#source-checkpoints).

## Merge Safety

### Auto-Rebase for PRs

When using `--pr` or `merge_mode: pr`, if a PR becomes conflicting (main moved ahead):

1. `hashd merge` automatically attempts rebase
2. Uses `--force-with-lease` (safe force push)
3. Retries status check after push
4. Blocks for human if rebase has conflicts
5. Max 3 rebase attempts before escalating

### Review Requirements

The merge command respects the forge's review settings. Each backend maps its own review states to one common decision (`approved`, `changes_requested`, `review_required`, `none`), and a review row's state to `approved`, `changes_requested`, `commented` or `none`; core compares only those:

| Review Status | Behavior |
|---------------|----------|
| **approved** | Merge proceeds |
| **none** | Merge proceeds (no review required by repo) |
| **changes_requested** | Blocks while preserving the PR state; reject creates a FIX, merge checks again. At-head vs stale/undated classification follows the [head test](#the-head-test-on-a-forge-changes-requested-verdict). |
| **review_required** | Blocks until required reviews are complete |

### Check Requirements

| Check Status | Behavior |
|--------------|----------|
| **success** | Merge proceeds |
| **pending** | Merge proceeds (for slow bots like CodeRabbit) |
| **failure** | Blocks until checks pass |

### Force Push Safety

- Only force-pushes to PR branches (never main)
- Uses `--force-with-lease` to prevent overwriting others' work
- Only applies to worktrees managed by hashd

### Rebase Resolution Safeguards

Automated rebases preserve authored work. Machine git calls disable rerere.
Generated-conflict healing requires build ownership on both branch and base,
then regeneration from the rebased tip; scaffolds, hand-written files and
delete/modify conflicts do not qualify. A failed rollback is reported explicitly.

AI resolution retains the correct branch identity and verifies the build and
the merge gate's own command before publishing. It does not repair a failed
verification itself: it stores the evidence, keeps the resolved branch, and
either hands an authorized ruling to one planned FIX or parks at
`merge_test_failed`. Text conflicts it cannot resolve park at
`merge_conflicts`. Missing/skipped gate commands do not claim verification or
retire outstanding repair obligations. Deadline, refusal, lease, transport and
authentication failures are not verification failures; a push rejected with no
identified cause is one only when the configured verification, re-run once on
the revision it tried to publish, fails.

A cancelled AI resolve rolls back only after its running attempt or recovery
activity has ended, within that activity's StartToClose: the cancel reaches it
on its next heartbeat, and the activity answers it with the step it had
reached and the error it stopped with. The rollback record names the
operator's cancel, that step and that error. A cancel that lands after the
activity has finished leaves its result standing but starts no runner
continuation: the workstream's standing `resolve_continuation` failure names
what the resolve completed, the cancel, and `hashd show` then `hashd run`
(see **Return to the interrupted work**). A
forced cancel (the resolve execution cancelled, then sent `force-cancel` on
the same run; a failed signal leaves a plain, waiting cancel) does not wait:
it rolls back at once, and the record names the forced interrupt and says
the git work in the worktree may have been cut off partway.

A publish can heal proven build-owned conflicts; other conflicts preserve the
pre-rebase branch when rollback succeeds and report any rollback failure.
Exact ownership probes, regeneration rules, limits and implementation exceptions
are in [Rebase resolution safeguards](docs/DIFF.md#rebase-resolution-safeguards).

### Post-rebase semantic breaks (merge_test_failed)

A rebase can apply cleanly *textually* yet break the branch *semantically*:
a migration-number collision, a signature that changed on main, a helper that
moved. The build/test gate catches it, but the fix is usually mechanical when
the operator (or an agent) has the right evidence.

**One park, two entry points.** The post-rebase build/test failure -- whether
it surfaces during the runner's merge gate or during the merge flow's `post_rebase_test` -- routes to the single
`merge_test_failed` park. Only the *resolvable* subset lands there: the gate
emits a typed `verify_failed` outcome for a build/test failure on a cleanly
rebased tree, distinct from infra/config blockeds (fetch failed, not
configured, timeouts), which still go to `active`. No reason-string matching.

**The integrated branch is the repair checkout.** A rebase's integration is
complete once the direct rebase has applied, or once the regeneration-assisted
rebase has finished its replay and its tip regeneration has recreated every
taken path with a passing build. On both paths the branch then stays at the
integrated revision whatever the post-rebase verification returns. A build or
test failure reaches recovery against that HEAD, and a FIX it authorizes runs
there. A timeout, a missing or unparseable build or test command, or a failure
to stage or commit the files the post-rebase build regenerated keeps the
integration, parks blocked with its report and authorizes no FIX. A
cancellation keeps it too and returns as an infrastructure error, recording no
code failure. Preparation that has not completed restores the pre-rebase
branch and removes only the files the attempt introduced: an ownership or
base-side probe, including its cancellation; a conflicted path the build does
not own; a one-sided conflict; a failed union merge, `--theirs` or
`rebase --continue`; a replay past its stop or restart bound; no configured
build; a tip regeneration that fails, times out, is cancelled or does not
recreate a taken path; and any other regeneration error. The direct rebase
aborts an unresolved rebase or a failed continue; before either rebase starts, a checkout the repair admission's checkout read refuses -- wrong, unnamed, detached, mid-operation or unmerged -- is left as found and parks on that refusal.

**A repair is admitted only on the checkout its failure was recorded on.** Before the story's FIX allowance is claimed or a FIX is bound, and again wherever a bound FIX is handed to the ordinary run, hashd reads the worktree with local Git and writes nothing to it. The checkout must be on the workstream's branch, with no rebase, merge, cherry-pick or revert in progress and no unmerged paths. HEAD must be the tested revision of the failure the repair relies on, a later integration a hashd record names, or a descendant of either; one the repository no longer holds is named and skipped. When that tested revision contains its recorded base, or is no longer held to show it does not, HEAD must contain the base. The commits a descendant adds are named in the route's record. Every tracked, staged or untracked non-ignored change must be at a path that had no working change when the same execution's merge-gate verification began. Nothing is fetched, built or compared with the remote branch. A refusal claims, binds and consumes nothing, leaves an already-bound FIX bound and undone, and stashes, cleans or resets nothing. The workstream stays at `merge_test_failed`, or an answer gets its admission refusal with the question still pending, and the record names the unmet condition, the branch or detached HEAD, HEAD, the tested revision and base, and every in-progress operation, unmerged path and unaccounted change. The merge gate reads the checkout the same way before its entry heal, its checks or either rebase touch it: a checkout off the workstream's branch, detached, mid-operation or holding unmerged paths is left exactly as found -- nothing is healed, rebased or aborted -- and the gate parks at `merge_test_failed` with that refusal on its record. AI resolve reads it the same way before its entry stashes anything, and parks such a checkout untouched where it was dispatched from, its record naming the refusal. A cleanup from an earlier attempt -- the gate's rebase abort and regeneration rollback, AI resolve's restores and its rollback -- first checks that the workstream has neither changed state nor recorded a handoff since that attempt began, and, for a gate attempt, that the story's merge-gate record has not claimed the allowance or bound a FIX since; one that has stands down, logs it, and changes nothing, and an AI resolve exit, handoff or recovery preservation whose restore stood down records and transitions nothing. That check still reaches the server once the resolve or merge gate has been cancelled or has passed its deadline: such a cleanup stands down only when the server answers that the worktree moved or cannot be reached, never because its own execution stopped. The checks into a resolve, its rollback and their workspace preparation first ask whether the worktree holds hashd's own unfinished resolve attempt of the story -- the rebase capture hashd wrote there, whose before tip and onto match the rebase-start record that attempt wrote, with no later resolve record saying the worktree was restored, kept or handed off -- and let such an attempt through to the restore whatever its branch, HEAD or operation in progress, while any other operation is refused. That attempt is put back by one restore, which can be run again from whatever it finds: it ends a rebase or cherry-pick with git's own abort, checks the branch out at the tip the capture names, keeps every leftover in a pinned stash and removes the capture last, recording the restore before it does. A resolve that is cancelled or times out during its attempt leaves the attempt as it stands, the agent's unfinished work included, and keeps the capture; so does one whose own cleanup stands down with its rebase or cherry-pick open. Its rollback finds the attempt and restores it, and when that cleanup stands down too, or the worker is lost, the next resolve of the story does. So does a merge gate whose rebase abort or regeneration rollback stood down because the worktree moved on: it announces no block, records no gate row and goes on to no repair, and its run records the stand-down as its own run row's failure at `merge_gate` without applying an exit state, clearing the new owner's stamps or emitting a run outcome. The run's own release of the workstream's runner claim, on every exit of that leg, lands only while the workstream holds no claim or that run's. A gate or heal activity that errors, is cancelled or times out with no verdict, a cleanup retry that lands after another run claimed the workstream, or a release whose bounded retries all fail and so cannot show the workstream is still the run's, records its failure at `merge_gate` on its own run row, leaves the other run's claim, stamp and state as found, applies no exit state and emits no run outcome; a failed heal releases before its block for that reason. The final-review concerns check's error exit records its failure at `final_review` on its own run row and announces its `run_failed` only after its release lands. A run whose workflow is cancelled schedules no release: it closes as `run_cancelled` without a failed row. One that stood down only because ownership could not be read parks as before, the note on its reason. An execution that claimed the allowance and stopped before binding a FIX leaves it consumed, an empty FIX list answering an OBSOLETE ruling included: a later one claims and generates nothing, and its park reports the failure as `Merge gate failed: <X>`.

**Evidence on the park.** The durable failure record carries the first real
error lines plus a summary of what moved on main (commits since the branch's
base + the files both sides touched), so the reason stands whole before anyone acts. `i` (AI-resolve) is the primary recovery from
`merge_test_failed`, alongside `hashd merge` (retry), `add-commit`, and
`hashd run` after an out-of-band fix; while a recovery question is pending
(below), the answer replaces `add-commit` and `hashd run`. That run is an ordinary pipeline-forward
dispatch (no `--run-anyway`): it re-runs the merge gate and lands at
`ready_to_merge` for final review when the gate passes, at `merge_conflicts`
when the rebase now conflicts, or back at `merge_test_failed`. It does not
replenish the automatic FIX allowance. A failing re-run from either recovery
park records its evidence and parks without attempting an automatic FIX or
spending its allowance.

**The AI-resolve semantic-break leg.** Dispatched from `merge_test_failed`
(the source state is threaded server-side; no new verb), AI-resolve rebases
onto current main. If that now conflicts, it falls through to the textual
conflict legs. If it is clean, it runs the configured build and the merge-gate
test, and publishes on a pass. The build runs here as on the textual legs --
the tip regeneration, which commits what the build rewrites before the gate
verifies the tree -- so the branch published is the tree verified. A build
that failed without a verdict (timed out, killed, never launched) leaves no
required check behind, so this is where its retry verifies it.

The textual legs run the same gate command before they publish (see
[resolver safeguards](docs/DIFF.md#rebase-resolution-safeguards)), so wherever a gate command is
configured no AI-resolve leg reaches a push against a branch that command never
judged, and a narrower check -- a green build gate, a required repair check --
cannot carry a branch past a failed gate command.

Where the two entry points differ is what they owe when NO gate command
resolves. The semantic leg is dispatched over a recorded gate failure, so an
unconfigured gate is the failure it reports, and it parks. The textual legs
are publishing a resolved branch rather than landing one: an unconfigured gate
leaves them with the logged caveat (the merge is where that hard-blocks), and
they run whatever required repair checks still stand, or skip the verification
altogether when none does. Both treat the operator's explicit `tests_skipped`
as the opt-out it is and publish, and neither reports a gate that did not run as
one that passed. Otherwise the difference is only where they start: the semantic
leg is dispatched onto a clean rebase, the textual legs arrive at one after
resolving conflicts.

**A failed verification goes to a planned FIX or parks; the resolve does not
repair it.** On either leg, a build or gate command that fails commits nothing
and resets nothing: the resolution is finished work, and the branch stays at the
resolved revision with a clean tree restored loss-free -- a failed tip
regeneration's own uncommitted edits and the untracked files it introduced are
dropped, and anything else left behind is stashed. Never `merge_conflicts`.

A command that ran and exited non-zero returned a verdict on the tree and
*establishes* the failure. That is not proof the code is broken: a child
service that fails to start inside an otherwise-launched test command exits
non-zero exactly like a broken build, and no structural field separates them.
An established failure is recorded as the workstream's current merge-gate
failure (`merge_gate_repairs`, under the story's recovery key), so its command
stays required verification whatever the configured commands say next, until
an ordered qualifying workstream verification pays that command's obligation, or
full reset, checkpoint reset or replan retires the record. A later failure
renews only its command and preserves other unpaid checks, prior discharges,
retained repair evidence and the spent allowance. A
command that timed out, was killed by a signal or never launched (a missing
binary, an unstartable harness), and a leg where no gate command resolves where
it requires one (a `merge_gate_test_cmd` that does not parse, on either leg; an
unconfigured gate on the semantic leg), reached no verdict: the park is
*unjudged* and concludes nothing, and parks at `merge_test_failed`
(`resolve_test_failed`). The `ai_resolve` record names the kind of check
(`Test Verification Failed` / `Build Verification Failed`), says whether it is
established or unjudged, and carries the retries. Cancellation is not a
verification outcome: a cancelled resolve stores, records and parks nothing.

**An established failure is handed to a planned FIX.** Still at `resolving`,
the resolve takes it through the [merge-gate recovery
decision](#merge-gate-recovery-decision), sharing the story's one FIX
allowance with the runner. The adjudicator decides and gives direction; nothing
edits code inside the resolve. A test failure judged OBSOLETE schedules a test
correction; a test failure judged REGRESSION or a build failure judged FIXABLE
schedules an implementation correction. FIX generation receives the ruling
whole with the requirements, the failed command, the tested revision and the
evidence, and the one FIX it returns is appended with the allowance consumed
and its required verification bound in the same write. The resolve then moves
`resolving -> implementing` (`resolve_resume_run`) from every origin -- an
interrupted merge gate, a publish or merge attempt, with or without a PR --
publishes nothing, and starts one ordinary `run:{project}:{ws}` workflow, which
takes the FIX through tests, review, commit, the merge gate and final review
even when the failure arose after an earlier final review. Its `ai_resolve`
record is not a success: it names the failure, the ruling and the FIX -- and
this resolve's own failure too, when that is a different one -- offers
`hashd run` for a continuation that did not start, and stops standing once the
FIX commits.
A preservation of the worktree that fails or cannot be confirmed stops the handoff, and recovery preserves before it binds anything: the workstream parks at `merge_test_failed` (`resolve_test_failed`) with that failure as its reason, no FIX newly bound, the allowance unspent and no move to `implementing`.

**Recovery runs as an activity of its own.** The resolve attempt that
establishes the failure records it with its evidence and its current
merge-gate failure, then stops: the workstream stays at `resolving` and the
tree at the tested revision. `ResolveWorkflow` then schedules the recovery
activity with a fresh budget built from the recovery's own limits -- the base
comparison at `test_timeout`, the adjudicator and FIX generation at their stage
timeouts, each with the activity margin -- so time the attempt spent resolving
conflicts spends none of it. Recovery reruns no rebase, conflict resolution or
verification. Before acting it revalidates what it was handed: a workstream no
longer at `resolving` is left alone, so a recovery that already moved it
cannot append a second FIX, and a failure the story's merge-gate record no
longer holds as current parks on that revalidation step with nothing
recovered. The worktree is then admitted against that failure, and again just
before the FIX is appended: on the workstream's branch, at the tested revision
or a descendant still containing its base, with no operation in progress, no
unmerged path, and no working change at a path already changed when the
resolve's verification began (the attempt hands recovery the baseline it took
then). The FIX generation record of an admitted append carries that
admission whole, naming the commits since the tested revision. A refusal parks
on the admission step with its facts on the record, appends and consumes
nothing, and leaves the tree as it is: nothing is stashed or aborted. A
recovery that does not complete -- its own failure, a timeout or a
cancellation -- runs once and is compensated against the failure the attempt
recorded: the workstream leaves `resolving` for `merge_test_failed` with that
failure's evidence still the standing record, naming the recovery step it
stopped on where one is known, and no generic crash record over it. A recovery
that stopped once a FIX was bound -- its own append, or a FIX it found bound --
and before recording the handoff lands at `implementing` with that handoff
recorded instead, naming the FIX and `hashd run`, and naming this resolve's own
failure beside it when the FIX is bound to another -- once that handoff's
admission admits the worktree, which runs before the rollback restores
anything; a refusal lands at `merge_test_failed` with no restore. A binding
that cannot be read fails the rollback rather than reading as no FIX. Cancellation stays
terminal: nothing continues from it. A conflict phase that times out or is
cancelled before any failure is established keeps the attempt's existing crash
compensation.

```mermaid
flowchart TD
    ATTEMPT["Resolve attempt: rebase, resolve, verify"] -->|Established verification failure| RECORD["Record failure, evidence and current merge-gate failure; stay at resolving, tree at tested revision"]
    ATTEMPT -->|Resolved, publication failure, conflict or unjudged park| EXISTING[Existing attempt exits and crash compensation]
    RECORD --> RECOVERY["Recovery activity: own budget (test_timeout + adjudicate + fix_generation)"]
    RECOVERY -->|Workstream no longer resolving| NOOP[Nothing run or recorded]
    RECOVERY -->|Failure no longer stands| REVAL["merge_test_failed: revalidation step on the record"]
    RECOVERY -->|"Worktree not admitted, at the start or before the append"| ADMIT["merge_test_failed: admission step on the record, tree untouched"]
    RECOVERY -->|FIX scheduled| HANDOFF["resolving -> implementing; one run unless one is live"]
    RECOVERY -->|"FIX scheduled, handoff not admitted"| REFUSED["merge_test_failed: refused handoff on the record, FIX bound, tree untouched"]
    RECOVERY -->|No FIX| PARK["merge_test_failed: recovery step on the record"]
    RECOVERY -->|Failed, timed out or cancelled| COMP["merge_test_failed: failure's evidence kept, stopped step named"]
    RECOVERY -->|"Stopped after its FIX was bound"| BOUNDFIX["resolving -> implementing: handoff recorded, no run started"]
    BOUNDFIX -.->|"Handoff not admitted"| REFUSED
```

A FIX already bound and still undone is owed work: a later resolve hands off to
it with no adjudication or generation, before anything could publish past it,
whether its verification still fails or now passes. Every such handoff -- a
resolve's before it publishes, recovery's, and the rollback's -- first admits
the worktree against the failure the FIX is bound to, under the same conditions
as recovery's admission. HEAD may also descend from a later integration: the
record's current failure when it names another revision or base, the resolve
integration the latest handoff of that FIX recorded, the result of each
completed hashd rebase recorded for the workstream in its project and target
repository that connects to the failed tested revision (the first starting at
it, each later one at an earlier connected result, conflict-resolved ones
included; a trial or unrecorded rewrite never counts), and, before publishing,
the revision this resolve's verification began on and the base it rebased
onto -- so a verification that resets or rewrites the branch is not admitted
through it. The handoff's
record carries the admission whole (HEAD and every commit since the anchor),
and names that verified revision and base when the admission went through
them, for a later handoff of the same FIX to accept. A refusal publishes
nothing, leaves the FIX bound and undone, records the admission on a failed
`ai_resolve` record that is never read as a handoff, and leaves `resolving`
for `merge_test_failed` with the tree as it is: nothing is cleaned, stashed or
aborted. That record, like an admission park's, says the tree was kept, and a
rollback that lands either one -- after a park transition that did not land,
or a crash -- restores nothing under it. A spent allowance, a story
with no problem or acceptance criteria, an adjudicator or base comparison that
cannot complete, and a generation that fails or declines or an append a
competing plan write refuses all park at `merge_test_failed` with nothing
consumed; the record names that step and its own failure. AI resolve stays the
retry only while the allowance is unspent: over a spent one a resolve schedules
no FIX, so that park's recorded help names `hashd show`, add-commit, `hashd run`,
`hashd merge` and `hashd close` instead. A park written while a recovery
question is pending names the answer in place of add-commit and run, which the
server refuses.

**CANT_TELL stops on base-red evidence or asks for repair guidance.** A test
ruling with typed `fails_on_base` attribution uses the shared base-red
Diagnostic before any new question opens. It parks at `merge_test_failed`
without FIX generation or allowance use, rendering the recorded go-anyway
refusals and any inconclusive fresh-worktree comparison. Its standing
`ai_resolve` record keeps the established verification and preservation steps;
its help offers inspection, correction and rerun, add-commit repair, or close,
without answer or unchanged AI-resolve advice. Existing same-failure pending
questions and bound-FIX replays retain their routes. Availability still comes
from the server's action guards.

Other CANT_TELL rulings park at `merge_test_failed`
with nothing consumed and, in the same park, opens one blocking,
workstream-scoped `merge_gate_recovery` clarification with a caller-managed
round, so no other pending question is superseded. It carries
a server-authored question asking what correction the FIX should make so the
failed command passes, with a free-form repair-direction answer and no offered
choices. Both the recovery driver and the API writer enforce this contract,
including when the caller supplies a question or options: wording that asks to
count, accept or pass the failure cannot become the actionable question or an
answer choice. The judge's complete proposed question, diagnosis, options and
lean are retained as evidence, alongside the complete failure evidence -- kind,
command, tested revision, base comparison and output. The question is bound to
that failure and to the story's `merge_gate_repairs` record.
Opening it consumes no allowance. The park's `ai_resolve` record names the
pending question and `hashd answer <ws>`. A later resolve that establishes the
same failure leaves it pending and parks without adjudicating again. It is
superseded, with `clarification_changed` published, once its failure is
overtaken: the failed command passes on the branch (as the gate's own command
or only as a required check), a different failure is recorded, a FIX is bound
to the record, the runner claims the allowance, or the workstream closes.
Clients read it through the ordinary clarification surfaces. While it is
pending, answering it is the one repair-direction path: the
`no_pending_recovery_question` and `no_run_past_recovery_question` guards
refuse `add-commit`, and any run over the park's all-done plan, which would
reach the merge gate without a clarification check, so the endpoints refuse
them wherever the workstream goes next (a `hashd merge` that lands at
`merge_conflicts` or aborts to `ready_to_merge` included; a run with work left
stops at its clarification check instead), `hashd show` drops them from its
next steps
(its action list prints `add-commit` as blocked with the question's reason), the
TUI, web and bot withhold them and offer the answer, and the park's recorded help is
`hashd answer`, `hashd show`, `hashd merge` and AI resolve. `hashd merge` and AI
resolve stay available.

#### Answering a merge-gate recovery clarification

The answer to a pending `merge_gate_recovery` clarification is the human's
repair direction for the failure the adjudicator could not settle. It can
schedule one FIX, or, when it explicitly asks for fresh verification with no
change, rerun final review and the full merge gate; it cannot count, accept,
waive or pass the failure. Existing pending questions remain readable and
answerable through this same workflow;
their older wording does not cause them to be rewritten or superseded.
`hashd answer <ws>` at
`merge_test_failed` sends it to that clarification alone: no other pending
question is answered, and nothing else is dispatched. The route admits it only
while the clarification's failure is still the current failure on the story's
`merge_gate_repairs` record, no FIX is bound to the record, the allowance is
unconsumed and no answer workflow for the clarification is live. Each refusal
is a 409 whose source names the rule (`answer.recovery.failure_superseded`,
`fix_bound`, `fix_claimed`, `in_flight`), with nothing changed. Every other
clarification kind, and every other state, keeps the ordinary answer admission.
An answer that picks one of the question's options by number or label is
resolved to that option's text with its note at admission. The complete raw
submission is kept beside it and resolved by the same parser at recording:
the workflow, saved answer and bound ruling all carry the option and note.

Offered recovery choices explicitly name the supported operation (`command:
fix`): planning a corrective FIX for the code or tests. The adjudicator's
complete alternatives remain recovery evidence, not executable choices; their
labels and explanations are visible in the question's context.
Both the workstream answer and `POST /clarifications/{id}/answer` refuse an
unsupported selected option synchronously, including one from an older
question without executable intent. Number or label picks, with an optional
note, are recognized without guessing from wording. The 409
`answer.recovery.unsupported_option` Diagnostic retains the complete selected
alternative and reason, and names `hashd run <ws> --run-anyway` only when its
current availability offers it; otherwise it carries the standing records'
next steps, or close when none are recorded. No answer is saved, no workflow
or agent starts, and the question stays pending with its plan and FIX
allowance unchanged. Free-text repair directions keep the asynchronous FIX path and all existing admission guards.

An admitted answer starts `recovery-answer:{project}:{ws}:{clarification}`
(`WorkflowExecutionErrorWhenAlreadyStarted`). While it runs the workstream reads
`runtime_status = running` -- at `merge_test_failed`, and at `active` after the
hand-off until the run it starts takes over -- so the question is not offered
again, and it emits `answer:` progress phases. Its first activity runs once
(`MaximumAttempts: 1`), because it appends to the plan and transitions the
workstream:

- **Replay.** A FIX bound for this clarification is this answer's own (the
  workflow is a singleton per clarification, and the question is answerable
  only while pending). Still undone, it skips generation and goes straight to
  the hand-off.
- **Generation.** FIX generation receives the question, the answer whole, the
  story's problem and acceptance criteria, the failed command, the tested
  revision, the stored evidence (diagnosis, base comparison and complete output)
  and the plan. There is no re-adjudication, story edit, breakdown, reset or
  rebase. An answer that directs neither a correction nor a rerun is declined:
  like a failed generation it appends and consumes nothing, and the
  clarification stays pending.
- **Rerun.** Generation may instead read a free-text human ruling as an
  explicit request to run the failed verification again with no code, test or
  environment change (`{"rerun": true, "reason": ...}`), exclusive with a FIX
  and a decline; an adjudicator ruling, a picked option, a waiver or an
  ambiguous answer never yields one. The same worktree admission runs, then the
  same guarded write saves the answer alone: nothing is appended, claimed or
  bound, the completed plan is unchanged and the workstream stays at
  `merge_test_failed`. The run the continuation starts is the ordinary one
  from there, now past `no_run_past_recovery_question`: a fresh final review
  and the full merge gate on the current base, whose failed or unjudged result
  parks again. A rerun is fresh verification, not baseline acceptance (`Go
  anyway`). A correction that also asks for verification is a FIX.
- **Append.** First the worktree is admitted against the record's current
  failure, on the workstream's branch, with no working change accounted, since
  an answer is not the execution whose verification failed. A refusal
  (`worktree_not_admitted`) writes nothing: no FIX, no claim, no saved answer,
  and the clarification stays pending. Then one write saves the answer on the
  clarification, consumes the allowance, binds the failed command as required
  verification with the human ruling (question, answer and the clarification's
  id), and appends the FIX. The FIX generation record written right after it,
  before the hand-off, carries the admission whole (`bind_admission`), naming
  the commits since the tested revision. The write refuses, writing nothing,
  unless the workstream is still at `merge_test_failed` with the plan
  generation read, the clarification is still pending for the same failure and
  nothing is bound -- so a competing add-commit, run, AI resolve or second
  answer that lands first leaves no second FIX. A refused append that finds
  this answer's own FIX bound finishes that FIX's hand-off instead.
  `clarification_changed` is published after the commit.
- **Hand-off.** `merge_test_failed -> active` through `add_fix_commit`,
  skipped when it already landed. Before it moves, the worktree is admitted
  against the failure the FIX is bound to, as every resolve handoff of a bound
  FIX is: HEAD may also descend from the record's current failure, a
  resolve's recorded integration or a connected recorded rebase result, and no
  working change is accounted, since the verification that failed ran in
  another execution. The append's admission, and the hand-off on replay, offer
  the same connected rebase results, so an answer still binds and hands off
  after hashd rebased the failed tip; the bound FIX still requires the full
  failed command as verification and the run still gets a fresh final review.
  A refusal transitions
  nothing: the answer stops at admission, the FIX stays bound and undone, and
  the worktree is left as it is.

A second activity then starts exactly one ordinary run through the server's
run dispatch, unless a run is already live. The run takes the FIX through
implementation (the implementer and reviewer are given the question and answer
beside the failure's evidence), tests with the failed command as required
verification, review, commit, the merge gate and final review.

Every outcome but a cancellation is the workstream's `recovery_answer`
operation_result, carrying the ruling whole. Once this answer's FIX is bound --
as reported, or read off the binding when a failed activity could not say -- a
succeeded row states it scheduled, which retires the answer's earlier failures
and the park record that asked for the answer. The row carries the hand-off's
admission when the hand-off was admitted and, when the attempt that appended
the FIX reports it, that append's admission (`bind_admission`), each whole,
naming the commits since the tested revision or integration it admitted from.
A stop after the append -- a hand-off the admission refused, with the
admission on the row -- or a
continuation that is not confirmed, adds a newer failed row naming that FIX
and `hashd run <ws>`; it retires when the FIX is done. When the workflow could
not say whether its append landed, the record reads the binding, and a FIX
found there is reported as scheduled with no run started for it. A saved rerun
is a succeeded row (`rerun: true`, no FIX); one whose continuation is not
confirmed, or whose reply was lost with the question answered and no FIX bound,
adds a failed row naming `hashd run <ws>`, which retires once a run starts
after it. The fresh verification needs no new obligation: the retained record
keeps the failed command required until an actual execution after the failure
pays it, never a cached or pair-reused pass. An answer directing neither a
correction nor a rerun is a refusal, recorded as the `declined` operation outcome
with the complete ruling and decline reason explaining why no FIX was
scheduled. It leaves the question pending, the plan and binding unchanged and
the allowance unspent. Its help never invites another answer. At record time,
the server prefers `hashd run <ws> --run-anyway` only when current availability
offers `run_anyway`, including runner availability. Otherwise it preserves the
standing record's complete applicable next steps, excluding another answer and
currently withheld run, add-commit and close commands. With no applicable
standing help it offers add-commit or close only when their current guards
permit them, falling back to inspection when neither is available. A pending
recovery question withholds add-commit and both run variants over an all-done
plan. Other stops before
the append retain their recovery: answering again, `hashd show` and `hashd close` while the
question is still pending and a new answer could get further; for an admission
refusal, the same help the answer route gives that refusal (AI resolve for a
failure no longer current, `hashd run` for a bound FIX, then `hashd show`),
and `hashd show` alone for a worktree not admitted, whose row carries the
admission; only `hashd show` and `hashd close` when the story has no
requirements for a FIX to serve; and `hashd show`, add-commit and close once
the question is no longer pending. Only the row offering the answer again stops
standing once the question is no longer pending; a row naming the FIX, or
written after the question had closed, stands.
Cancellation records nothing: before the append the clarification stays
pending, after it the FIX stays bound. `hashd run` takes such a FIX up: the
run's select finds it bound and undone at `merge_test_failed` and hands it off
through `add_fix_commit` before continuing to `implementing`, and skips that
hand-off when it already landed. The same admission runs first. Admitted, the
run's `mc_selected` row names it; refused, the run fails at select without a
retry, its `run_failed` record carrying the refusal and the admission whole,
and the workstream stays at `merge_test_failed` with the FIX bound and undone.

```mermaid
flowchart TD
    Q["merge_test_failed: pending merge_gate_recovery clarification"] -->|hashd answer ws| ADMIT{"Admitted? failure still current, no FIX bound, allowance unconsumed, no answer workflow live"}
    ADMIT -->|No| REFUSE["409 answer.recovery.*: nothing changed"]
    ADMIT -->|Yes| WF["recovery-answer:{project}:{ws}:{clarification} (runtime_status running)"]
    WF --> BOUND{"This answer's FIX already bound and undone?"}
    BOUND -->|Yes| HADMIT
    BOUND -->|No| GEN["FIX generation: question, answer, requirements, failed command, tested revision, evidence, plan"]
    GEN -->|"Neither a correction nor a rerun"| DECLINED["Answer refused: declined record with current server advice; no answer-again help; question pending, nothing consumed"]
    GEN -->|"Generation failure"| PENDING["Recorded; clarification stays pending, nothing consumed"]
    GEN -->|One FIX or a rerun| BADMIT{"Worktree admitted against the current failure?"}
    BADMIT -->|"No: recorded with the admission, hashd show"| PENDING
    BADMIT -->|"Yes, a rerun"| SAVE{"Same guarded write: answer saved alone, nothing appended, claimed or bound?"}
    SAVE -->|No| PENDING
    SAVE -->|"Yes: still merge_test_failed"| LIVE
    BADMIT -->|"Yes, a FIX"| APPEND{"One write: still merge_test_failed, same plan, clarification pending for the same failure, nothing bound?"}
    APPEND -->|"No, and no FIX of this answer bound"| PENDING
    APPEND -->|"No, but this answer's FIX is bound"| HADMIT
    APPEND -->|"Yes: answer saved, allowance consumed, verification and ruling bound, FIX appended"| HADMIT{"Worktree admitted against the FIX's bound failure?"}
    HADMIT -->|No| HREFUSED["Recorded at merge_test_failed: FIX scheduled, then run not continued with the admission: hashd run ws; FIX bound, tree untouched"]
    HADMIT -->|Yes| HAND["merge_test_failed to active (add_fix_commit)"]
    HAND -.->|"Stopped before it landed"| RETRY["hashd run: select admits the worktree, hands the bound FIX off (add_fix_commit), then implementing; refused, the run fails at select"]
    HREFUSED -.-> RETRY
    HAND --> LIVE{"Run already live?"}
    LIVE -->|Yes| DONE["Recorded: FIX scheduled or merge gate rerun (succeeded)"]
    LIVE -->|No| RUN["Start one ordinary run: for a FIX implement, test, review, commit, merge gate, final review; for a rerun final review and the full merge gate"]
    RUN -->|Started| DONE
    RUN -->|Not confirmed| ACTIVE["Recorded: FIX scheduled or rerun saved, then run not continued: hashd run ws; retires once a run starts for a rerun"]
```

A resolve that recorded its verification failure and then stopped before its
own park -- a crash, or a park transition that did not land -- still lands at
`merge_test_failed` (`resolve_test_failed`), as does one that recorded a
refused handoff; one that recorded its handoff
to a FIX lands at `implementing` (`resolve_resume_run`) with the FIX kept: the
workflow's rollback and the stale-resolving snapshot self-heal both read the
`ai_resolve` record written since the workstream last entered `resolving`.
Neither heals a workstream holding a bound, undone FIX to `ready_to_merge` or
`pr_open`.

**A rejected push is verified once.** A push can fail after verification
passed with no cause git's own result identifies -- a pre-push hook that
declines, typically after running its own checks. Hook output is not evidence
hashd can judge: it is never read for a verdict or a command. The rejection is
recorded as a publication failure first, so a resolve that dies during what
follows still leaves `resolving` as one. When a gate command or a required
repair check is configured, the resolve then re-runs that verification once on
the revision the push tried to publish -- after stashing, loss-free, whatever
uncommitted changes the worktree holds -- and ends in one of three ways:

- **Passes:** the publication failure, recorded again with the commands that
  passed on that revision and whether the gate's own command was among them,
  then one automatic retry of the same push on the same head. It is taken only
  when the gate's own command ran (a pass by required repair checks alone does
  not qualify), the branch ref and HEAD are still the tested revision, and the
  tree is clean -- nothing is stashed again -- and only once per entry to
  `resolving`, read from the records before any push: a re-executed or
  resumed resolve that finds a retry recorded since that entry pushes and
  verifies nothing: one recorded as published of the revision the branch
  still holds continues as a landed push, and otherwise hashd records its
  refusal to push again. A condition
  that fails is named on the record and nothing is pushed. The retry publishes
  the tested revision itself, never a branch ref moved since. The attempt is
  recorded before the push, and is the standing publication failure if the
  resolve stops after it -- including when the retry landed but its published
  outcome could not be recorded, which stops the resolve with an error saying
  the push landed. A retry that lands and is recorded takes the resolve's
  success exit --
  `implementing` through `resolve_resume_run` with the merge gate and final
  review still to run, `pr_open`, or `ready_to_merge`; nothing merges or
  approves. One rejected again is the standing publication failure, recorded
  with the retry spent and its own blocker, and leaves by the publication
  exit. The retry is the ordinary leased, behind-base-guarded push: no hook
  bypass, no agent, no repair.
- **Fails with a verdict:** an established verification failure, recorded and
  handed to a planned FIX or parked exactly as a pre-publication failure.
- **Reaches no verdict** (timed out, killed, never launched): the same park,
  unjudged.

Both store the command's evidence as below, and their `ai_resolve` record
carries the rejected push's record (`push_rejection`, with the hook's output),
which it replaces as the standing row. The hook's output stays there and in
the rejection's transcript entry, and never becomes the verification's
evidence. A worktree no longer at that revision, or one the stash cannot clean,
is not verified: the publication failure says so. With nothing configured to
verify, the rejection stays a publication failure, and deadline, refusal,
lease, transport and authentication failures run no verification and are
never pushed again. No agent launches, and a verification the resolve's
cancellation stops adds nothing to the rejection already recorded.

**What the park stores.** A resolved pre-publish command that does not clear
writes the same durable post-rebase run row as the merge path: command, exit
code, tested revision, complete output and bounded tail. This covers semantic
and textual gate runs before push, including required repair checks, the
verification of a rejected push, and the build every leg runs at the tip.

The park record cites that row instead of copying the output. Its one-line
reason and twenty-line excerpt therefore point to durable evidence. A failed
write is marked `output_unrecorded`, so the tail is not presented as the full
record.

A resolved command that times out, is killed or never launches is stored the
same way with `gate_unjudged`: it reached no verdict on the tree. Its command
and output still reach the next FIX implementer; the marker records that the
failure is unjudged, and withholds none of its evidence.

An unconfigured or unparseable gate resolves no command and creates no such
row. Its configuration help remains in the leg's record and transcript.
Otherwise that help would replace the workstream's latest real post-rebase
failure and reach the next implementer instead of the earlier failing command.

**Return to the interrupted work.** A preserved `merge_gate` substage identifies
a stop in the runner, whether or not a PR exists. Successful AI resolution
returns to `implementing` (`resolve_resume_run`) and starts the ordinary
`run:{project}:{ws}` workflow. Its completed plan proceeds through the shared
merge gate and final review; resolving conflicts does not approve the branch.
The resolver uses the same lifecycle-locked continuation as AC amendments,
waits for dispatch confirmation, then releases its own workflow.
A failed handoff leaves the resolved work intact, and a scheduled FIX bound,
and records the workstream's standing failure as a `resolve_continuation`
operation result, not a run outcome: no run started, so there is no run to
report against and none is invented. It names what the resolve completed and
kept, the reason, and the dispatch's own Diagnostic. A cancel before the
dispatch says no run started; any other failure says the run may already be
running, and leads with inspecting it before a retry, and is never dispatched
again on its own.
A hold does not fail the hand-off. Before the dispatch the completed resolve
holds at its continuation boundary (see **Restart holds**), acknowledged,
while a restart hold stands, keeping the resolution
or the scheduled FIX it completed; the release resumes the dispatch, and
nothing the resolve did is repeated or undone. A hold that lands between the
boundary's check and the dispatch is refused by admission before anything
starts, and that refusal alone returns the resolve to its boundary to wait
for the release. Startup recovery does not stand in for it: the startup
release signals the acknowledged resolve, which then dispatches its run. Both name `hashd show` and then `hashd run`. A run of the
workstream already started since the resolve began answers the hand-off, and
nothing is recorded; otherwise the record stands until a run of the
workstream starts. Post-PR publish/merge resolution retains its existing
PR-aware exit.
Snapshot recovery must not infer runner completion from a clean worktree.
If the resolver is confirmed closed before handoff, recovery returns to
`merge_conflicts` for another AI-resolve attempt, to `merge_test_failed`
when that resolve recorded a verification failure, or to `implementing` when it
recorded handing off to a FIX -- never to merge-ready.

---

## Review Scoping Rules

**Review-content invariant:** A change cannot inherit a review result from the
code it changes. Approval applies to reviewed content, not merely a run, stage,
or commit identity. Human or agent edits that change reviewed material must
return through test and review before commit or merge, including after final
review. `qa_gate` checks recorded test status and approval; it does not rerun
tests or perform a review. For the plan's final planned micro-commit and for
FIXes the build runs before the per-commit review and the test command runs
after final review, at the merge gate; each review states the evidence it has
(see **Order of the all-complete leg**). A SHA-only rewrite with demonstrated patch
equivalence does not by itself invalidate a review.

Review, retry, and adjudication handoffs preserve the complete text of the
findings and rulings they select. Scope, severity, and supersession determine
which records apply; size does not. Never truncate decision-carrying text:
an omitted finding can become an unintended deferral. Hard delivery failures
must surface as failures, not partial instructions. Raw log excerpts are
distinct from findings and rulings.

Per-commit stage reviews are **stable records** about the code at the moment they ran. They are never filtered by `run_id`, but their `concerns` do not carry forward into later implementer prompts. Instead, per-commit concerns form a single-shot pool for the first final review only.

The first final review includes active per-commit concerns with commit provenance.
After completion, `concerns_pool_consumed_at` is set on the workstream. Subsequent
final reviews see an empty per-commit concern pool; they retain previous
final-review context and the approved accepted deviations described below. A replan deletes the retired attempt's reviews and clears the mark with them, so the next attempt's first final review
receives its own pool.

A partial replan (`from_commit`) keeps the records of the code it keeps:

| Record | Kept code (before the boundary) | Discarded code (boundary and later) |
|--------|---------------------------------|-------------------------------------|
| Per-commit reviews | kept | deleted |
| Final reviews | -- | deleted (their verdict covered the replaced code) |
| Commit failures | kept | superseded, by id |
| Delivered-concerns mark | cleared, so the next first final review receives the kept and new concerns once | |
| Transcripts | never deleted | never deleted |

The rejection path (`hashd reject`) and micro-commit planning path (`hashd story add-commit`) pull the most recent final review by review type and recency, without filtering by run. The latest final review is always the one the user is reacting to.

Final-review records and agent invocation evidence carry the real run identity
when called from the engine. This is bookkeeping and traceability, not a
read-side scope filter.

### Review Scope and Final-Review Currency

Because `run_id` is not a read filter, it cannot say what a review graded. A per-commit stage review and a final review routinely share one run, so a run-id comparison reports a micro-commit approval as current work on the branch. Records are told apart by kind; run identity answers only the narrower ownership question below, and never selects. Both answers are derived by the server and carried on its reads.

**Scope** rides every `ReviewDetail` -- the workstream snapshot's `review` block and `GET /reviews/{id}` -- and names what the record graded, from the row's own identity rather than its run: `branch` for a final review, `microcommit` for a record naming one micro-commit (the per-commit stage review, the scope adjudication), `workstream` for a record naming neither. The history list `GET /workstreams/{id}/reviews` serves raw review rows and carries no scope.

**Current review** is the snapshot's `review` block, selected server-side by
`currentSnapshotReview` (`server/internal/api/snapshot.go`):

- With a pending micro-commit or FIX, select that exact ID's latest stage-review
  attempt, or null if none exists. An earlier commit's review cannot substitute.
- Once all commits are done, select the final review only when currency is
  `verdict` with a matching `review_id`; otherwise return null. Running or
  verdictless attempts cannot revive an earlier verdict.
- A recorded PR does not select a review.

**Stale** (`ReviewDetail.stale`) is set only on the snapshot's selected review. On a selected final review it is true exactly when the currency answer the `final_review_current` guard reads (`review.FinalReviewCurrencyOf`) is readable and not current. It is false when that answer is current, including after a newer run row that did not change the story's changes, such as the synthetic run a failed post-rebase merge test records. It is false when currency could not be read, false when the answer is not current only because the latest verdict was never applied (that review was not replaced by later work, and it is the one to read), and false at `merged`. On a selected per-commit review it is true when the review's run is not the workstream's latest run.

A stale review is history, never the current verdict, and history never fills an empty selection.

**Currency** is the workstream-level `final_review_currency` block on the workstream snapshot, in one of four states:

| State | Meaning | Derived from |
|-------|---------|--------------|
| `running` | A final-review attempt is executing; any stored verdict is an earlier attempt's | A durable `final_review` runner substage stamp confirmed by run-workflow liveness -- the outer-leg runner report |
| `unavailable` | The latest attempt ended without a verdict, so there is no current one | A `final_review` stamp whose run workflow is gone; or the last run patched with `failed_stage: final_review` and no verdict of its own; or a latest `final_review` row whose outcome is `error` |
| `verdict` | The recorded final review is the latest attempt's own outcome | The latest `final_review` row, selected by kind |
| `none` | No final review has ever been recorded | No `final_review` row and no failed attempt |

The states are evaluated in that order, and each arm exists because the one after it would otherwise answer for a case it does not cover:

- A killed attempt leaves the stamp behind with its workflow gone and the run row unpatched until housekeeping reaps the stamp on the `final_review` timeout, hours later. Liveness -- not the stamp -- is what makes a stamp evidence, so a stamp whose workflow is verifiably gone reports `unavailable` rather than reviving an earlier approval as current for that window. The stamp arm carries the runner block's own exclusions: a terminal workstream keeps the stamp that saw it merged, and an active-operation stage carries one naming a leg that is not executing, so neither reads `unavailable`.
- A round that fails writes a real review row carrying `error` where the verdict goes, and patches its run with `failed_stage: final_review`. That row is the record of an attempt that ended *without* a verdict; reporting it as one would have the same payload say both things.
- Only the failed run's own verdict answers for it. Ownership is the row's `run_id`, which the final review persists with the run it was invoked under -- an ownership test on a record already selected by kind, never a selection. A review carrying no run id (`hashd internal stage-review` invoked outside a run workflow) belongs to no run and is not adopted by whichever run is latest.

Every input is a persisted row plus that liveness answer, so a server restart re-answers identically.

**Merge needs a current verdict.** Merge from `ready_to_merge` and `final_review_with_concerns`, PR create from `ready_to_merge` (at `final_review_with_concerns` PR create is refused and names reject and approve), the merge from `pr_open` and `pr_approved`, and the merge retry from `merge_test_failed` carry the `final_review_current` guard. It passes when the currency state above is `verdict` and the change hash that verdict recorded equals the change hash of the story's branch over its merge base now (`review.FinalReviewCurrencyOf`): the review stays current while the story's own changes are unchanged. A clean rebase onto a moved base keeps it current, and so do the merge gate's own changes: its commits at and after the rebase (a migration renumber that keeps migration content, the post-rebase regeneration, the trailing-whitespace fix, and the verify phase's `merge_doc_update` documentation commit), the ownership heal's owned-file regeneration, a second rebase in the verify phase when the base moved, and a fully verified AI conflict resolution. Each gate phase that ends without a stop, and each heal that commits, records an operation result (`merge_gate_changes`, carrying `automatic_rebase_recovery`) linking the branch's change hash as it entered to the one it left, and currency follows those links from the reviewed hash. Any other change after the approval -- a fix commit, an operator or agent commit, an edit, a commit pushed to the PR, a conflict resolution nothing verified, or a migration whose content changed (the merge's migration-review stop) -- makes it not current, including when it lands between the approval and the gate's entry. What the base's moves break is the post-rebase merge tests' to find. A verdict recorded with no change hash is not current, so it costs one more final review. At `ready_to_merge` a reject or concerns verdict that a run recorded and then failed at final_review without applying (no park at `final_review_with_concerns` after it, which also covers an operator's `approve` out of that park, no automatic FIX round for that run, and no nit dismissal of that review) is not current either: the workstream rests there only because the checkpoint failed, so the refusal names the review and its verdict and `hashd run` re-reviews. At `final_review_with_concerns` merge stays the operator's deliberate choice. A failed hash read refuses as "could not be read", not as stale. A PR's forge review and CI gates apply on top of the guard. The guard applies in every autonomy mode. Merge reconciliation is the exception: a canonical landing record or a stored merged observation for the linked repository-and-PR key (including a stopped watch) offers and admits `start_merge` without reading final-review currency, its records, or branch publication parity, even if an earlier attempt changed the branch. It does not make the review current for PR creation, rerunning review, or other actions. Admission retains lifecycle locking, busy and ownership checks, and revalidates the reconciliation decision under its write lock. Begin's live PR read remains authoritative: an open result must pass normal open-PR currency, merge-gate, and publication eligibility before any merge mutation. The landing `start_merge` edges (`ready_to_merge`, `final_review_with_concerns`, `pr_open`, `pr_approved`, `merge_test_failed`, `merge_conflicts`) also carry the `merge_gate_passed` guard, which fails while the workstream's latest run has `failed_stage: merge_gate`, passes otherwise (including a concerns park at `final_review`, the post-rebase synthetic `post_rebase_test` run, and the `merged` archive finish, which does not carry it), and is skipped under merge reconciliation (and merge readmission). Where either `final_review_current` or `merge_gate_passed` refuses at `ready_to_merge`, `pr_open` or `pr_approved`, `hashd run` is offered (the table's `run` row there, guarded by their composite negation `needs_final_review_or_merge_gate` and `no_active_work`, since a PR create keeps the workstream at `ready_to_merge` while it rebases and pushes); `hashd run` is refused and names `hashd merge` only where both pass. A publish to an existing PR records the workstream at `pr_open` without these guards, whoever ran it: the branch is on the PR either way.

### Answered workstream clarifications

Fresh and resumed implementers and reviewers receive answered workstream
clarifications as historical Q/A evidence, including question context, original
blocked commit IDs, rounds and answer chronology. Blocked IDs record where the
question arose, not a rule that every answer applies to every later task. Local
answers stay local; explicit broader human rulings apply across their stated
scope, and the latest applicable ruling supersedes conflicting older plan or AI
instructions. Agents interpret that scope; Hashd does not infer or persist it
from keywords. Identical answers in the same recorded question batch and answer
round render once with every question and origin retained. Distinct rounds stay
separate, and missing legacy creation or answer times do not justify deduplication.
The resumed reviewer renders this evidence from its context reload even
when its session predates the answer. Existing answer persistence and
per-rejection guidance remain separate.

### Operator Guidance (workstream_guidance)

Operator guidance -- rejection feedback and replan instructions -- is an append-only record in the `workstream_guidance` table, sharing the reviews identity convention (`project`, `run_id`, `workstream_id`, `story_id`, `microcommit_id`). The same scoping rule applies: `run_id` is write-side provenance only, never a read filter. `(project, story_number)` is the durable story anchor (guidance survives workstream removal and re-creation); reads serve the target’s stored textual ID, while unresolved `story_id` text stays verbatim and supplies no exact-ID lookup fallback; `microcommit_id` NULL means workstream-wide. All rows are standing: the per-commit review loader pulls every row scoped to the commit or the whole workstream, newest first, and the newest one renders as the prompt's HUMAN GUIDANCE section. There is no consumed/applied lifecycle.

#### PR Review Finding Ledger

PR/MR review threads from the forge are durable external findings. They are not the same thing as the single-shot per-commit concern pool above.

`GET /workstreams/{id}/pr/threads` calls `forge.ListReviewThreads`, serves the threads to its caller, and folds the same fetch into `pr_review_findings`, deduped by the forge-stable thread ID. A root its adapter exempts from readiness (`ReadinessExempt`) is retained in the ledger with its exemption, but stays outside ordinary findings and Markdown replacement folding. Matching saved triage may select it explicitly. The forge owns resolution: hashd writes `resolved_by_forge` only when the forge reports `IsResolved`, and writes `outdated` only when the forge reports `IsOutdated`. Hashd does not close or self-resolve review findings -- an operator editing or excluding a finding in the rejection draft changes that one FIX's selected findings; it does not settle the thread. A reject that folds forge threads into its FIX records each one's `folded_into_fix` and `folded_at` in the FIX's own transaction, which the PR panel's `presentation` reads to tell a thread already handed to FIX work from a new one.

Reconciliation runs when the operator reads threads, including when a rejection draft loads its optional forge section through `GET /workstreams/{id}/review/findings?include_forge=true`. Loading a section does not select it for submission. Both routes share the thread reader and ledger reconciliation; only Reject withholds forge findings when local work is ahead of the PR head. Upserts preserve `first_seen_sha` / `first_seen_at`, so a finding keeps the commit it first appeared at even as GitHub re-anchors the underlying comment to each new head on push. A ledger write never costs the caller its threads: the forge round-trip has already succeeded, so a failed reconcile is logged and the threads are served anyway.

`/pr/threads` starts no rejection. Beside the threads it reports the PR head and the checks status for that head, each reviewer's current verdict with the commit it covers and a freshness of `at_head` or `unknown`, and the local branch compared with the PR head as `equal`, `ahead`, `rebased`, `behind`, `diverged` or `unverified`. Only current findings are served: a thread the forge reports resolved or outdated is stale, and so is a verdict given on an older commit than the PR head, and neither is served; Reject folds the same current threads (`currentForgeThread`), so a stale thread never feeds a fix round either. The readiness beside them is still judged from every thread the forge returned except a `ReadinessExempt` root, since it states what the forge will allow. Each thread carries a one-line `summary`, the first line of its text with no knowledge of its author or format: the forge's own plain text where it serves one (`text`, GitHub's `bodyText`), else its Markdown read as text by goldmark with code blocks and raw HTML left out -- and links to itself on the forge, or to the PR when the forge gives it no link; its full body is served beside it. When the local branch is not the PR head, the threads and verdicts are still served, labelled `evidence_head: pr_head`, with a `notice` naming the comparison and the publish command; `withheld` is always false on this route. Reject keeps its withhold: with local work ahead, `include_forge=true` refuses with 409 rather than offer findings about a head the operator has moved past.

Reconciliation is two-sided. A thread can stop being reported without ever being resolved -- its author deletes the comment, or a rebase destroys the anchor it hung on -- so each pass also stamps `absent_at` on every finding for that PR it did not touch (the upsert refreshes `last_seen_at`, making an older stamp exactly the set that went missing). Absence is recorded *beside* `status`, not over it: `status` remains whatever the forge last said, `absent_at` is what hashd observed. A thread the forge reports again has its `absent_at` cleared, because absence describes the last pass rather than a terminal state. The row itself is never deleted -- an absent finding is still part of the PR's history.

```mermaid
flowchart LR
    P[Operator: P -- push branch to PR] --> RV[Coworker / automated review]
    RV --> F[Forge PR/MR review threads]
    F --> T["/pr/threads"]
    F --> R["/review/findings?include_forge=true"]
    T --> L[(pr_review_findings)]
    R --> L
    T --> D["Forge review: provenance, all threads"]
    R --> M[Rejection draft forge section<br/>open threads only; client-selected inclusion]
    M -->|explicit selection| FIX[FIX task findings + separate human guidance]
    FIX --> P

    C[Per-commit concern pool] --> FR[First final review only]
    FR --> X[Consumed once]
```

Each completed micro-commit publishes the branch to origin, including its long-lived PR, before marking the step done. `P` also explicitly publishes the branch and moves no FSM state. The publish is a force-with-lease, because the merge flow's rebase legs legitimately rewrite this branch's history and a plain push can never publish a rebased branch; the lease refuses if the remote gained commits the worktree has never seen, so a colleague's concurrent push is not overwritten -- with the one caveat recorded under the publish invariants, that a branch with no local tracking ref is fetched once and the lease primed from that tip. Only open, current forge threads are offered; the selected and edited findings are saved to the next FIX with separate guidance.

The ledger is durable and reconciled across review cycles. The concern pool is internal review context consumed once by the first final review. Keeping them separate prevents stale per-commit notes from leaking into later prompts while preserving forge-owned review threads until the forge itself says they are resolved or outdated.

#### Two-Phase Review Context

Every final review receives the story's problem, non-goals, current and descoped
ACs, resolved planning and workstream clarifications, and available build/test
results. Planning answers retain round order; later rounds supersede conflicting
earlier answers. Git context names
the repository/worktree, resolved base and branch commits, and their merge base.
The complete changed-file inventory, stats and diff share that comparison. Diffs
under 1,000 lines are included whole; at 1,000 or more the entire diff is omitted,
never truncated. FIX and test/review adjudication share this policy, retaining
the exact comparison and complete file inventory. Branch context does not widen
the assigned task. Historical findings inform review but do not add requirements.

Per-commit reviewers may record `accepted_deviations`: short explanations of
justified departures from the commit description. Each commit's latest review,
only when approved, supplies these to every final-review round, separately from
the one-shot findings pool. They inform review of the current code, never override ACs or
operator rulings. Missing entries are not inferred from implementer claims.

Final review uses different context depending on whether a prior final review exists:

1. **First final review** (no prior `final_review` record): Human decisions plus the single-shot per-commit concerns pool. This gives the reviewer cross-commit concern awareness once, without leaking stale concerns into later cycles.

2. **Subsequent final reviews** (prior v2 `final_review` exists **and** FIX commits in plan): The previous final review's findings formatted as a verification checklist, plus human rejection feedback extracted from the most recent FIX commit. Per-commit stage notes are omitted -- they cause echo/doom-loop problems where the LLM re-raises concerns that FIX commits already addressed.

Falls back to human decisions when: no prior final review, prior is v1 (no structured fields), no FIX commits in the plan (e.g. manual `hashd review` re-run), or the checklist would be empty. The per-commit concerns pool does not refill after `concerns_pool_consumed_at` is set.

The verification checklist (loaded from `prompts/review_verification_section.md`) instructs the LLM to verify each item against the diff, mark resolved items, and only re-raise what is demonstrably unfixed.

When Reject loads forge findings, saved triage for the same PR at a different published head produces a stale-triage warning, including an examination with no recommendations. Current triage, another PR’s triage, and no saved examination do not produce that warning. The warning leaves manual Reject and source selection available and stays outside exported findings Markdown. CLI, Web, and TUI offer manual Triage findings again only when the server’s `available_actions` offers `pr_triage`; no retriage is automatic. Unpublished-work withholding remains separate and keeps its existing refusal for explicit forge selection.

### Operator rulings

An operator ruling dismisses a finding for the rest of the workstream. Rulings are ACK-NNN entries in `workstreams.acknowledged_concerns`, appended by any of three paths:

- `hashd workstream acknowledge [<ws>] [<finding-ref>]`
- `hashd reject --dismiss "<finding-ref>: <reason>"` (repeatable)
- `POST /workstreams/{id}/acknowledged-concerns`

Dismissal references may mix internal review items (`2073#F1`, `2073#C2`)
and stored forge threads (`forge#704`, as printed by `hashd show`). Each must
belong to the target project and workstream. Forge dismissals copy the complete
stored body and file location, including evidence for resolved or absent threads;
they require no forge refresh and never resolve threads. Every dismissal is
validated before side effects, including withdrawing auto-merge. Explicit
dismissals also work with replacement findings, including an empty file or stdin.
At an open PR, explicit valid dismissals with empty final findings and no guidance
record only standing rulings, including manual dismissals without triage. This
succeeds without a FIX, plan or stage change, PR mutation (including auto-merge
withdrawal), implementation dispatch or instruction to resume implementation.
The selection used before auto-merge withdrawal also supplies the final decision;
any unpublished-work warning is returned for declines-only submissions too.
An empty submission with no dismissals still refuses. A refused FIX records no
rulings; a successful FIX records them atomically with its plan change. Repeating the same covered text and reason keeps the standing
ruling rather than adding another entry.

Every reviewer round that can raise findings receives the whole list, read from the workstream row when that round loads its context, so a ruling recorded between rounds reaches the next one: the per-commit stage review (fresh, closed-list or resumed session), the final review's full round and its delta round, and the within-round repair redraft (the verifier redraft and the format retry). Implementers receive the same list as accepted concerns to preserve. A project `review_repair.md` override that renders without the rulings fails the redraft rather than running it blind.

Reviewers are told that a finding matching a ruling, by the rule it is an instance of and by its text, is not a finding and is not raised again, and that a ruling's reason is not relitigated. The one exception is new evidence the ruling did not have -- a test that now fails, the same defect in a different file. Such a re-raise names the evidence and sets the finding's `ruling` field to the ruling's ACK id, which is recorded as given and changes neither severity nor blocking.

A ruling lasts the whole workstream: it survives FIX cycles, rebase, retry, reset and replan, and ends only when the workstream is removed. The server does no matching or filtering against rulings; whether a finding matches one is the reviewer's judgment.

### Per-stage artifact passing

- **Agents** (reviewer and implementer prompts in the per-commit loop): evaluation artifacts are fresh per cycle. The reviewer sees the current diff plus story/AC context; the implementer sees the just-completed review's feedback. Prior evaluation cycles are not carried in the prompt. Answered operator clarifications are a durable exception: both roles receive the historical Q/A evidence described above, including answers originating at earlier commits.
- **People** see the whole history, across attempts.
- **Concern lifecycle**: concerns flagged in per-commit reviews persist at workstream level until the first final review, then drop. Concerns do not flow to next per-commit implementers.
- **Operator guidance** (`hashd reject <id> -f "<text>"`): the operator's free-text guidance for a specific reject is passed to the next implementer attempt via the human-guidance section -- per-cycle on that implementer surface (signal-borne, cleared after first use). A reject that lands on a closed run (orphan recovery) and a replan additionally record the guidance as a standing `workstream_guidance` row, which keeps informing every subsequent review of its scope (see Operator Guidance under Review Scoping Rules). At review gates, `-f` is optional and additive: hashd folds the gate findings into the FIX commit by default, while human guidance appears first and takes precedence.
- **Per-commit oscillation check** (in `stage_concern_triage`): the explicit exception that uses cross-run historical context. It runs once a selected micro-commit has at least two prior stage reviews, whether the commit is a regular `COMMIT-...-001` or a `COMMIT-...-FIX-001`. It detects "going in circles" on the same finding, including A -> B -> A and persistent identical reviews. It does not treat partial progress as oscillation: if `(A, B)` becomes `A`, the workstream is still converging. Pure `A -> A` needs three consecutive identical reviews before escalation. FIX commits continue to use their structured fix history. A triage judge whose agent call fails after the agent attempt ladder (a classified failure, an in-process kill at `stages.concern_triage.timeout`, or a prelaunch refusal) leaves no ruling, so the run ends `failed` at `concern_triage` before the micro-commit is implemented, in every autonomy mode. Its `run_failed` record is titled `The concern-triage judge could not run: <reason>` and carries the same `failure_code`, deadline keys, usage-limit keys and `output_transcript_id` as the adjudicate judges' failed stop, the output recorded as a `concern_triage_response` transcript row. The failure reaches the workflow as an activity outcome, so no Temporal retry re-runs it. A reply that arrives but cannot be parsed is not a failed call: the check logs it and the run proceeds.

Principle: agent evaluation artifacts are current; answered operator clarifications remain durable historical evidence. Artifacts visible to humans are cumulative.

### Reject Behavior

| State | Feedback | Effect |
|-------|----------|--------|
| awaiting_human_review | Typed feedback (optional) | Iterate on current commit |
| final_review_with_concerns | Final-review findings folded by default; optional `-f` guidance | Generate FIX commit |
| ready_to_merge | Latest internal findings by default; optional forge inclusion or complete override, with separate human guidance | Generate FIX commit |
| pr_open | Latest internal findings plus open forge threads and current changes-requested review bodies by default, or a complete override, with separate human guidance | Keep PR open; append FIX commit |
| pr_approved | Latest internal findings plus open forge threads and current changes-requested review bodies by default, or a complete override, with separate human guidance | Keep PR open; append FIX commit |

**Durable PR:** rejecting a PR never closes it. At `pr_open` and `pr_approved` the server folds, by default, the latest applicable internal findings, the PR's open forge threads and the bodies of current changes-requested reviews -- those submitted against the PR head, or undatable -- whether or not `-f` guidance is given; other gates keep internal-only defaults and fetch forge findings only when requested. A failed default forge read refuses the reject before anything changes; `--no-forge-findings` rejects without forge findings, skipping the read of both threads and review-level requests. When local work is ahead of the PR head, the default read is withheld: the reject carries on with the internal findings and guidance and returns the withhold as a warning (an explicit `--include-forge` refuses instead), and with nothing else to fold it refuses, naming the withhold and `hashd pr push`. A reject names its sources: internal findings by default, forge findings by default at the PR gates, either left out, or a complete replacement; human guidance is separate. Replacement findings, including empty files/stdin, refuse source selection flags; `--include-forge` refuses `--no-forge-findings`. Omissions never enable a source. Explicit dismissals remain usable with replacements. Empty selections never restore defaults; a new FIX needs findings or guidance. With neither, explicit valid dismissals record only rulings and keep the PR in review; with no dismissals, the submission refuses. The same PR gains the FIX and is reused after implementation. Exclusion does not resolve a forge thread; resolution remains with its reviewer.

#### Low-touch finding disposition: FIX completion is authoritative

**Current assigned implementation, not shipped behavior.** The feedback work
has reached a held checkpoint; finding identity, commit-derived disposition and
executor timeout decisions are unsettled.

Its intended workflow records selected findings on a FIX and marks them
Addressed only after the ordinary implementation/test/review/commit path succeeds.
Selection, creation, failure, skipping or an unfinished FIX do not qualify;
unselected findings remain unresolved. The successful committed FIX is
authoritative, with no extra implementer report, attestation or verification pass.
Only subsequent reviewer disagreement reopens a finding, retaining the response;
old thread flags,
re-fetches and unchanged verdicts do not. Native forge resolution stays separate.
Explicitly proceeding with unaddressed findings would warn without resolving them
or bypassing forge and unrelated safety guards.

Feedback processing only organizes supplied review material; it does not inspect
code, judge correctness, invent findings/severity or verify a FIX. Ambiguity stays
visible and all clients consume the same disposition. The
[adapter and classification design](docs/FORGES.md#7-review-feedback-adapter-contract)
records the current design; this section does not declare those paths delivered.

#### Reject Fold Loop

Saved triage prefills Reject only for the same PR key, exact published head SHA,
and unresolved stable forge thread ID. Matching outdated threads are an explicit
exception to ordinary `currentForgeThread` selection; unmatched threads, internal
findings and review-level requests retain their existing rules. Unpublished-work
withholding and source exclusions apply as before. Closed-PR Rework and
merge-gate rejection keep their existing requirements.

Readiness-exempt discussions also retain ledger references for submission; their
exemption still excludes them from ordinary Reject and Markdown replacement folding.
Fix guidance and Decline reasons are loaded whole as editable defaults. CLI,
Web and TUI allow reversal, text editing and omission before submission. The CLI
exports matching defaults as a JSON draft through `hashd review findings ID
--include-forge`; `--findings-file` accepts that edited draft without a TTY and
without reading the forge. Malformed recognizable triage drafts are refused before
submission. Ordinary Markdown replacement remains supported.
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

Loading and editing create no standing rulings. Only submitted declines record
rulings. A mixed submission appends one FIX with the final selections and
guidance and writes its rulings and carried thread identities atomically. An
all-decline submission with no selected findings or guidance records only its
rulings, leaving the PR, stage and plan intact and dispatching no implementation.

```mermaid
flowchart TD
    IG[Internal gate: final_review_with_concerns / ready_to_merge] -->|hashd reject| F["Latest internal findings + optional forge findings<br/>or complete submitted override"]
    PG[PR gate: pr_open / pr_approved] -->|hashd reject| PF["Latest internal findings + open forge threads<br/>+ current changes-requested review bodies<br/>or complete submitted override"]
    PF -->|forge read fails| REFUSE
    PF -->|local work ahead of PR head| WH["forge findings withheld;<br/>warning names the withhold"] --> CONTENT
    PF --> CONTENT
    F --> CONTENT{Findings or human guidance?}
    CONTENT -->|none, no dismissals| REFUSE["Refuse without mutation"]
    CONTENT -->|none, explicit dismissals at open PR| DECLINES["Record rulings only; remain in PR review"]
    CONTENT -->|present| M["FIX-N from selected findings + separate guidance<br/>(HUMAN INPUT takes precedence; PR preserved)"]
    M --> IMPL[FIX-N implement pass] --> REV[review]
    REV -->|approved| DONE[proceed]
    REV -->|same concerns recur| OSC{recurrence?}
    OSC -->|2nd, below threshold| INF["informed retry:<br/>fold + recurring history"] --> IMPL
    OSC -->|persists a -> a -> a / a -> b -> a| ESC["park at the human gate -> approve / reject"]
```

### Rejoining an existing runner

`hashd runner join-link <id-or-name>` is available to the runner owner or a
server administrator. It issues a single-use grant without changing the runner
ID, grants, placements or assignments. Expiry follows grant issuance, using the
join lifetime. The current session remains valid until redemption;
`hashd runner connect -` stores the replacement session and installation CA.
