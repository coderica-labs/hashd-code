# Jira Connector

Resolves Jira issue references into prompt/chat context. It supports Jira Cloud
and Jira Server/Data Center API reads. It does not create hashd stories or run
a background sync daemon.

Through the connector host's `sync_apply` write bridge it can add a note or a
pull-request link, as a comment, to an issue hashd already has attached; see
[Outbound notes](#outbound-notes). Opt-in, it moves an attached issue's status
when the project subscribes to an event, using defaults or `jira.lifecycle`
overrides; see
[Lifecycle moves](#lifecycle-moves). Through `create_story` it finds or creates
the issue for a hashd story; see [Tracker stories](#tracker-stories). Opt-in,
it links an approved Arc's children to the Arc's issue and to each other; see
[Arc children](#arc-children). Those are its only writes: it never closes an
issue other than by a lifecycle move, and never reopens one.

## Setup

### Jira Cloud

1. Go to https://id.atlassian.com/manage-profile/security/api-tokens
2. Create an API token
3. Configure hashd:

```bash
hashd connector jira configure --set url=https://your-company.atlassian.net
hashd connector jira configure --set project_key=PROJ
# Your account. Search, preview, planning, notes/tracker writes and `check`
# use it; solo chat references do not use it yet.
hashd connector login jira --destination https://your-company.atlassian.net \
    --method "API token" --field email=you@company.com
hashd connector jira check
```

### Jira Server/Data Center

```bash
hashd connector jira configure --set url=https://jira.company.local
hashd connector jira configure --set project_key=PROJ
# Your account. Search, preview, planning, notes/tracker writes and `check`
# use it; solo chat references do not use it yet.
hashd connector login jira --destination https://jira.company.local \
    --method "Personal access token"
hashd connector jira check
```

### Issue creation settings

Creating a Jira issue for a hashd story uses these settings:

| Setting | Meaning |
|---|---|
| `jira.project_key` | Project the issue is created in. Optional for references and searches, needed to create issues. |
| `jira.issue_type` | Issue type a hashd story is created as (for example `Story`), when no issue carries its label. Needed to create issues; there is no default. |
| `jira.link_back` | `true` or `false`: whether a created issue links to the story's page in hashd's Web UI. Unset is `true`. |

```bash
hashd connector jira configure --set issue_type=Story
hashd connector jira configure --set link_back=false
```

## Environment Variables

The connector host can supply these settings through the environment, without
writing them to disk:

| Variable | Overrides |
|---|---|
| `JIRA_URL` | `jira.url` |
| `JIRA_PROJECT_KEY` | `jira.project_key` |

Authentication is your own account, signed in with
`hashd connector login jira --destination <jira.url>` as in [Setup](#setup).

## Usage

Reference Jira issues in story text, acceptance criteria, and chat:

| Ref | Resolves to |
|---|---|
| `@jira:PROJ-123` | Specific issue by full key |
| `@jira:123` | Specific issue using `jira.project_key` |
| `@jira:OTHER:456` | Specific issue from another project |
| `@jira` or `@jira:issues` | Cached Jira artifact manifest |

Specific issue refs fetch through Jira on interactive resolution and then read
from `.cache/jira_sync/` in cache-only contexts.

Newly fetched issue artifacts include readable nested description text followed
by the source JSON response in the same cached Markdown file. This retains
formatting metadata and unrendered nodes without another Jira request. It does
not download referenced attachments or additional comment pages, and the live
cache is not an immutable planning-attempt snapshot. Older cached artifacts
remain readable and gain the source section when fetched again.

## Tracker stories

`hashd story link <STORY>` with no ref finds the issue labelled
`hashd:<project>:<STORY>` in `jira.project_key` and links it. When no issue
carries the label it creates one as `jira.issue_type`, labelled with it, and
links that; the label is the duplicate guard, because Jira has no idempotent
create. The created issue is the fixed view: the story's title as its summary,
and a description of the problem, the acceptance criteria and a line naming the
hashd story -- ADF on Cloud, escaped wiki markup on Server/Data Center, so
every character reads as the text it is. `jira.link_back` controls whether
that line links to the story's page in hashd's Web UI.

Refused, with nothing created:

- two or more issues in the project carry the label: each is named, and the
  right one is linked by its key (`hashd story link <STORY> PROJ-123`);
- `jira.issue_type` is unset and no issue carries the label;
- the story has no title, or its text contains the configured Jira credential.

On Cloud the label lookup goes through `/rest/api/3/search/jql`, which
Atlassian documents as eventually consistent: an issue created seconds ago can
be missing from its results. Jira's `reconcileIssues` closes that only for
issue ids the caller already holds, and a rerun does not hold the id of the
issue an earlier, failed link created. So a rerun of `hashd story link` within
that window, after a create whose link failed, can create a second labelled
issue; the next link then refuses the pair, naming both.

The lookup and the create use the story owner's own Jira account, as every
team-mode write does. A rejection from Jira, such as a description over the
site's field limit, fails with Jira's own message; nothing is cut to fit or
retried. Outbound notes then reach the created issue like any other linked one.
The code is `stories.JiraStories`, declared as `CREATE_STORY`.

## Arc children

Off unless the project turns it on:

```bash
hashd connector jira configure --set create_children=true
```

With it on, approving an Arc that is linked to a Jira issue gives each child
not yet linked its own issue, found or created exactly as in
[Tracker stories](#tracker-stories): an ordinary `jira.issue_type` issue in
`jira.project_key`, never a subtask, and refused the same way. Then hashd adds
the relations, each read first and added only when missing:

| hashd fact | Jira link |
|---|---|
| a child of the Arc | the child's issue **Relates** to the Arc's issue |
| a child that directly depends on a sibling | the sibling's issue **Blocks** the child's issue (the child "is blocked by" it) |

Only the issues hashd has attached are linked, by their numeric ids; hashd
infers no other relation. Jira's own parent field is left alone, since which
issue types may parent which is configured per site.

A link Jira rejects fails with Jira's reason and names the link to add, and
the child's `tracker_link` result records it once; the issues and links already
made stay, and the other children and planning carry on. Nothing is retried:
add a missed link in Jira itself, and link a child whose issue was not made
with `hashd story link <child> --tracker jira`.

## Lifecycle moves

The connector's `EVENT_HANDLER` moves an attached issue only when the project
subscribes the connector to the event in `jira.events.subscribe`. Without an
override, `requirements_approved`, `workstream_pr_link`,
`workstream_ready_to_merge` and `workstream_merged` move from Jira's `new`
category to `indeterminate` only; an issue already in progress is left alone.
`story_implemented` and `story_abandoned` target `done`; abandonment first
prefers a done-category destination named **Won't Do**, ignoring case, then
falls back to ordinary done resolution.

Defaults consider only destinations of transitions Jira currently offers.
With no eligible destination, delivery succeeds without writing. Several distinct remaining
destination names refuse, listing every offered choice and the relevant
`jira.lifecycle.<event>` setting. Duplicate transitions to one destination use
the first in Jira's order. **Existing unmapped subscriptions now apply these
defaults instead of refusing.** No subscription is added automatically.

An explicit `jira.lifecycle.<event>` overrides that event's default: `to` is
the status to move to, `from` every status the event may move the issue out of.
`workstream_started` and `story_closed_by_person` retain their existing behavior:
a subscribed event requires an explicit mapping.

```yaml
jira:
  events:
    subscribe: [workstream_started, workstream_pr_link, story_implemented, story_abandoned]
  lifecycle:
    workstream_started: {to: "In Progress", from: ["To Do"]}
    workstream_pr_link: {to: "In Review", from: ["To Do", "In Progress"]}
    story_implemented: {to: "Done", from: ["In Progress", "In Review"]}
    story_abandoned: {to: "Done", from: ["To Do", "In Progress", "In Review"]}
```

- **Explicit names resolve ambiguity.** "In Progress" and "In Review" can
  share a category; configure `to` and `from` when defaults cannot choose.
  Names compare ignoring case. A mapped move uses the first transition, in
  Jira's order, whose destination status is named `to`; a transition's own
  name is never matched.
- **Explicit `from`.** A mapped move acts only out of a status its `from` lists,
  and not when it is already at `to`; otherwise it is left as is, so a late,
  repeated or out-of-order event changes nothing. "Never backwards" is a
  property of the mapping, not of a ranking.
- **Done statuses are untouched.** An issue in Jira's done category is left
  alone whatever the event: nothing reopens an issue or moves it between two
  done statuses.
- **Only terminal events reach done.** `story_implemented`, `story_abandoned`
  and `story_closed_by_person` must map to a status in the done category, and
  every other event to one outside it; a workstream milestone never finishes
  an issue.
- **`attachment_shared`.** A terminal event moves the issue only when the event
  says no other unfinished story is attached to it (`"false"`). `"true"` leaves
  it as is; a missing or other value is refused with nothing changed.
- **Reported, not retried.** An ambiguous default, an unmapped
  `workstream_started` or `story_closed_by_person`, a configured `to` the
  issue's workflow cannot reach from where it is (the error lists every
  transition it offers), and a transition Jira refuses (a condition, a
  validator, a required screen field, with Jira's own message) are reported on
  the story. A transport failure says whether the move can have reached Jira.
  Nothing is retried or reconciled.
- **Read and transition are two requests.** The issue's status and the
  transitions it offers are read together, then the transition is sent, so a
  change made in between, by a person or by another event, is not seen.

## Cloud vs Server/DC Differences

| Aspect | Cloud | Server/DC |
|---|---|---|
| API version | v3 | v2 |
| Auth | email + API token (Basic) | PAT (Bearer) |
| Rich text | ADF | Wiki/plain text |
| Search endpoint | `POST /rest/api/3/search/jql` | `POST /rest/api/2/search` |

## Troubleshooting

**"Jira API 401: ..."** -- Auth failed. Check email, API token, or PAT.

**"Jira API 404: get project ..."** -- Project key doesn't exist or user lacks
access.

**ADF rendering issues** -- Cloud v3 uses ADF for descriptions. hashd reads by
extracting plain text; complex formatting may be simplified.

## Verification

`tests/fake_jira.py` is a Jira at the HTTP boundary, not a monkeypatch of the
backend's own methods, which would test the test. `test_backend_http.py`
builds `JiraSyncBackend` from a project directory pointing at it and drives
the real `httpx` client onto a real port, so a wrong URL, method, JSON body
shape or missing auth header fails there the way it would against a real
site.

No live Jira is contacted and no credentials are used.

Live suite: set `HASHD_LIVE_JIRA=1` and the settings listed at the top of `tests/live/test_live_jira.py`, then run `uv run --project packages/hashd-connector-jira --group dev pytest packages/hashd-connector-jira/tests/live -v`.

The outbound notes below are also driven through the **connector host**'s
`sync_apply` against the same fake, so the connector's own `SYNC_BACKEND`,
`MODIFIES_EXTERNAL` and `REMOTE_SCOPE` declarations are what is exercised.

### Outbound notes

`SYNC_BACKEND` is `outbound.JiraOutboundNotes`, which owns exactly the writes
the bridge documents: `comment` and `link_pr`, both posted as comments, and,
declared by `CREATE_STORY_PARENT`, `link_parent` and `link_dependency`, the
issue links of [Arc children](#arc-children).

- **Identity.** An attachment records the issue's numeric Jira `id`, and the
  bridge passes it as `external_id`. It is used as Jira's REST paths accept
  it; a key or project-local number is refused rather than resolved, because
  `JiraSyncBackend` would read `10042` as `PROJ-10042`, another issue.
- **Destination.** `REMOTE_SCOPE` is the configured site in exactly the form
  `reference_identity` records as `connection_id`, so the bridge refuses a
  write after `jira.url` (or `JIRA_URL`) is repointed.
- **Outcome.** A Jira rejection raises `JiraApiError` with Jira's own message.
  A transport failure raised before the request left says the note was not
  sent; any other may have reached Jira and says so, since a comment is not
  idempotent and a retry could duplicate it.
