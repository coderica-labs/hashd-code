# Connector System Specification

## Overview

Connectors extend hashd with external integrations (Figma, GitHub, Bitbucket, Jira). They're auto-discovered at startup through the `hashd.connectors` entry point group. Core never references a specific connector.

See [Building Connectors](packages/hashd-client/src/hashd_client/README.md) for the developer guide.

---

## 1. Connector Contract

Every connector declares its capabilities via module-level attributes in `__init__.py`. All are optional except `ACCOUNT_KIND` and `LOGIN_METHODS`.

```python
# packages/hashd-connector-my/src/hashd_connector_my/__init__.py

CONNECTOR_NAME = "my_connector"                    # unique, used as @ namespace
CONFIG_SECTION = "my_config"                       # config.yaml section

DOCTOR_CHECKS = [check_fn]                         # (project_dir) -> list[DiagnosticResult]
IS_CONFIGURED = is_configured_fn                   # (project_dir) -> bool

ARTIFACT_RESOLVER = resolver_fn                    # (project_dir, refs: list[str], fetch: bool) -> dict[str, ResolvedArtifact]
CACHE_DIR_NAME = "my_connector"                    # .cache/<this>/

TOOLS = [                                          # list of ToolSpec
    ToolSpec(name="my_browse", description="...",
             parameters={"query": "..."}, handler=fn),
]

LIST_CHOICES = list_choices_fn                     # (project_dir, source: str) -> list[AutocompleteEntry]; live choices for declared list_source names

READ_VERSIONS = read_versions_fn                  # (project_dir, items: list[StoredItem]) -> dict[StoredItemKey, ItemVersion]
ITEM_REFERENCE = item_reference_fn                # (project_dir, text: str) -> str; the ARTIFACT_RESOLVER argument for a typed id or web address

EVENT_HANDLER = handler_factory                    # (project_dir) -> object with handle(event) -> None
EVENT_TYPES = ("workstream_ready_to_merge",)       # the connector event types it takes
PROJECT_EVENTS = True                              # take each event once for the project, not once per attached item
EVENT_LISTENER = listener_factory                  # (project_dir) -> object with on_event(event) -> None; every live event

CONFIG_FIELDS = (                                  # project settings `hashd connector <name>` shows and writes
    ConfigField(key="url", label="Site URL", type="string", sensitive=False, required=True, destination=True,
                description="Your site's address."),
)

DISPLAY_NAME = "My Connector"                      # shown instead of the name
ICON_LIGHT = "icon-light.svg"                      # SVG files in this package: for light and dark backgrounds
ICON_DARK = "icon-dark.svg"
ABOUT = "ABOUT.md"                                 # markdown file in this package: the About page
ACCOUNT_KIND = "personal"                          # who owns the account: "personal" or "project"
LOGIN_METHODS = (                                  # how a person signs in to the destination
    LoginMethod(label="API token", description="...", help_url="https://...",
                fields=(CredentialField(key="api_token", label="API token", secret=True),)),
)
ACCOUNT_DESTINATION = site_of                      # (typed text) -> the destination an account is stored for
```

### Discovery

`discover_connectors()` finds connectors from one source:

1. **Entry points**: pip-installed packages declaring the `hashd.connectors` group

Import errors are logged and skipped. Namespace collisions (two connectors with the same `CONNECTOR_NAME`) are fatal -- hashd refuses to proceed.

Shipped connectors are registered in `pyproject.toml`:

```toml
[project.entry-points."hashd.connectors"]
github = "hashd_connector_github"
figma = "hashd_connector_figma"
jira = "hashd_connector_jira"
```

### Configuration

Web **Settings → Connectors** lists every installed connector from
`GET /connectors/overview`, with its declared name, icons, About and the
server's one-word state. Each connector's page edits its declared settings
(`PUT /connectors/config`), stores your own account from its `LOGIN_METHODS`
for the destination the server resolved (`PUT /connectors/accounts`), shows
what it does, and runs its checks as you (`GET /connectors/check`). Nothing in
the Web module names a connector. Editable settings that declare a `list_source`
offer a **Choices** control that requests the complete, fresh list on demand
(`GET /connectors/autocomplete?list=<source>`) as the signed-in caller without
caching. Selecting a choice updates the field in place without submitting the
form; if the tracker returns no choices or the lookup fails (rendered as a
Diagnostic), the form draft is preserved and operators can enter a value
manually and save through the existing configuration validation path.

In the TUI (`hashd watch`), **Settings → Connectors → Declared settings** lists
the same declared settings with their effective values and where each comes
from. Enter changes one through `PUT /connectors/config` (an empty value
saved with ctrl-s unsets this project's value), and **Test connection** runs
`GET /connectors/check` on the saved settings. A refused save keeps what was typed beside the full Diagnostic; a
save that landed shows the server's `warnings` and re-reads the values, so an
inherited one shows.

In the **Watch** section on a story-source connector's page, declared filters
carrying a `list_source` offer the same on-demand **Choices** control (leaving
undeclared filters, watch defaults, native queries and the import picker
unchanged). Requesting or selecting a choice never previews or mutates the
watch: picking replaces the value of a single-value filter (even when an
existing multi-line saved filter opened in a textarea) or appends a
multiple-value choice on its own line without losing typed or previously picked
entries, so picked and typed values combine one per line. When the tracker
returns no choices, omits a needed value, or the lookup fails (rendered as the
full shared Diagnostic), the active filter mode and current draft stay intact
so operators can continue entering values manually and submit explicitly with
**Preview**, **Turn on**, or **Save filter**.

Under **Advanced** on that page, and in the TUI **Project Configuration**, one
explicit setting key can be written under the connector's `CONFIG_SECTION`
for keys it does not declare. They do not load or prefill stored values. Save
writes a project override; an explicitly confirmed empty save writes a blank;
Reset removes only the named override. YAML configuration remains supported.

Connector `CONFIG_SECTION` declarations also enable `config set/get/reset` for
free-form dotted settings at system and project scope. This declares a
namespace, not field names or types: a typo such as `jira.ur` is accepted, and
the connector's loader/doctor owns field validation. A setting the connector
declares is written with `configure` (below) instead, which refuses any key the
connector does not declare: for example,
`hashd connector jira configure --set url=https://company.atlassian.net` writes a
project override. A credential is never a setting: it goes in an account, with
`hashd connector login <connector>`.

The existing project config batch API deep-merges partial connector objects, so
changing Figma's profile retains its file ID and other settings. Dotted-key reads
and resets use the same declarations. Schema-based completion/diff/reset-all do
not enumerate free-form connector leaves; address a known leaf or section
explicitly. Host discovery failures are reported instead of claiming a key is
unknown. Ordinary schema settings do not require a connector-host lookup.

### Named project watches: identity, previews and permissions

Besides each person's private watch, a project can hold named watches of a
connector: the project's own rules. The watch REST resource takes the name as
its `watch` query parameter (`GET`, `PUT` and `DELETE
/connectors/{name}/watch?project=<p>&watch=<watch>`, and `POST
/connectors/{name}/watch/preview?project=<p>&watch=<watch>`); without it,
each is the requester's personal watch, unchanged, and `DELETE` needs one.
`GET /connectors/{name}/watches?project=<p>` lists the project's named
watches of the connector, by name, each as `GET` of it reads it. A name is
lowercase letters, digits, `-` and `_`, starting with a letter or digit, at
most 64 characters, and a rule is identified by its project, connector and
name, never by whose account reads it: its saved state and its scan record
stay the rule's own whoever holds it.

- **Who.** Anyone who can see the project may read and list named watches.
  Only a server owner or admin previews, saves or removes one, anyone's rule
  included, in solo mode the one user; anyone else is refused
  (`connectors.watch.named.forbidden`) before anything is read. Project
  visibility applies first, as for every project route. No named-watch
  request reaches anyone's personal watch.
- **Holder and assignee.** A named watch records two people independently:
  its credential holder (`owner`), whose own tracker account its scans read
  with, and its `assignee`, whose the Suggestions or Stories it creates are.
  A new rule's are both its creator. A save naming `assign` (a user handle,
  resolved and checked as a story's assignee is) changes only the assignee;
  naming none keeps it. Choosing an assignee never chooses their account.
  A read reports the holder's account state, and its `refusal` is the
  requester's own, the one their preview or edit meets.
- **Edits move the account; turning off does not.** Any save but turning a
  saved rule off -- creating it, turning it on, naming a filter, an
  assignee or an intake -- is an edit: it is checked with the editor's own account, and
  makes the editor its holder. An edit of a rule another person holds is
  refused (`connectors.watch.transfer`, 409), naming whose account scans use
  now and that the editor's will replace it, until the same save names that
  holder's user id as `transfer_from`; one naming anyone else is refused the
  same way, so the save that lands is the transfer that was warned of. The
  assignee and the intake stay unless the save names them. Previews, refused or abandoned
  saves, turning a rule off and removing it never change its holder.
  Turning a saved rule off, and removing it with every editor's preview of
  it, need no account, no preview and no tracker read.
- **On only with the editor's own preview.** As for a personal watch, every
  save as on needs exactly the filter of the editor's own last successful
  preview of that rule, read where the connector points now, and the intake
  that preview ran for; another editor's preview never counts. A save starts no scan and creates no
  intake.
- **Whose account.** A named preview reads the tracker with the editor's own
  account for the connector's configured destination, through the same
  declarations, eligibility, declared and typed filters, native queries,
  watch defaults and unfiltered reads as a personal preview. Nothing falls
  back to another editor's, the project's or the host's account.
- **Each editor's own preview.** A successful preview is kept as that
  editor's last preview of that named watch (`connector_watch_previews`),
  with the filter it ran with, where it read, when, and every item in
  tracker order with its outcome or skip reason. It never replaces another
  editor's preview, another name's, or the editor's personal watch, and a
  failed preview leaves the last successful one as it was. Reading a named
  watch returns the requester's own last preview of it, never another
  editor's.
- **Intake choice.** A named watch creates Suggestions unless a save names
  `create: "story"`; `create: "suggestion"` turns it back. A preview names
  the intake it runs for the same way, or without one previews the rule's
  own (Suggestions for a rule not yet saved), and reports it as `create`, as
  does every read of the rule and its `last_preview`. Saved on, the intake
  must be the one the editor's last preview ran for (`connectors.watch`,
  409); any other value is refused (422), and so is `create` on a personal
  watch, which always creates stories. A rule creating Stories warns of the
  stories its preview would create and that planning does not sequence
  them, as a personal watch does.
- **Nothing else.** A named preview creates no suggestion, story or link,
  changes no saved watch or credentials, and starts no scan.
- **Intake.** A named watch that is on is scanned with the sweep's other
  watches (every named watch of the project first; see
  docs/ARCHITECTURE.md, **Watch scans run one project at a time**), reading
  with its holder's account as the rule then stands; a holder with no usable
  account fails the read, which imports nothing. Each item it marks create
  becomes an available Suggestion assigned to its assignee, one write each,
  listed with its source item in the rule's `last_scan.suggestions`; an item
  that fails does not undo the others. A rule creating Stories instead pulls
  each item in as a personal watch does (`PullInWatchItem`): resolved and
  captured with the holder's account, it becomes a queued feature Story
  owned by the assignee, placed on a runner as theirs and linked to the
  item, listed in `last_scan.stories`, and its planning is dispatched as the
  assignee with the captured item as its planning input. The same live-link
  re-check, retry reconciliation and capture cleanup apply, and a retry
  after the write dispatches the Story it created even once the rule is
  saved, removed or recreated since, such a Story then found by its link. Such a Story is marked `human_approval_required` and stops at
  `draft` for a person's approval after every planning round, on automatic
  projects too (WF.md, **Named-watch Stories stop for human approval**). That write re-checks that the rule is
  still on, so turning it off or removing it stops further imports. Nothing
  accepts the Suggestions it creates, approves the Stories it creates or
  starts their implementation. Each scan is of the rule's version the
  sweep listed: once the rule is saved again or removed, that scan reads,
  imports and reports nothing, and the next sweep scans the version that
  stands.
- **Scan failures.** Every read of a watch, personal or named, reports its
  last scan whole: `last_scan.account`, whose tracker account the scan read
  with, its stories or Suggestions, and `last_scan.failures`, every item it
  marked create and could not pull in, each with its source reference and
  its leg's complete Diagnostic; one item's failure keeps every other item
  the scan pulled in. `scan_failure` is the last reported scan's failure,
  with the account it read with: a failed tracker read, which imports
  nothing and leaves `last_scan` as it was, or a summary naming every failed
  item. It stays until a scan of the watch succeeds. A named rule's is
  visible to everyone who may read the rule; a personal watch's only to its
  owner. A scan reports once per run, whatever its activity retries, and a
  scan of a version saved since, onto another holder's account or not,
  reports nothing, except the items its record holds as failed -- a Story
  it committed whose planning then failed to start -- which it reports, and
  alerts, to the account it read with.
- **Scan alerts.** A failed scan alerts the rule's credential holder, the
  account it read with, under the rule's own alert, keyed by project,
  connector and name (`watch:@<name>:"<connector>"`) and not by whose account
  it read with: apart from the holder's personal watch's and every other
  rule's, and merged across repeated failures. A holder who cannot view the
  project gets none, and no administrator does instead. After a credential
  transfer, the rule's next failure ends the former holder's alert and goes
  to the new holder only. The rule's next clean scan clears only its own.
- **Overlapping watches: the first live import wins.** A watch skips an item
  that already has a live record in the project: an open or dismissed
  suggestion, a story created from it, or a story that links it (an unlinked
  link does not count). A watch applies that rule when it reads and again
  inside the write that creates its suggestion or story, so of competing
  intakes, retries and overlapping watches the first to commit wins. Later
  ones are answered with that record, and its kind (suggestion or story) and
  owner stay as they are. An attempt that is refused or fails leaves nothing
  behind, so the item stays eligible. An ordinary `hashd plan import` still
  ignores links: it refuses only an item with an open or dismissed suggestion
  or a story created from it.

**From the CLI.** `hashd connector <tracker> watch` names a rule after its
verb; with no name, every verb is the person's own watch, as before, and
sends the same request. There is no `--name` flag.

```
hashd connector jira watch list -p app
hashd connector jira watch show triage -p app
hashd connector jira watch preview triage --filter status_category="To Do" --create story -p app
hashd connector jira watch on triage --filter status_category="To Do" --create story --assign bob -y -p app
hashd connector jira watch off triage -p app
hashd connector jira watch remove triage -p app
```

- `list` and `show` are open to every project member; `preview`, `on`,
  `off` and `remove` of a rule to a server owner or admin, as above, and a
  refusal prints whole. `remove` needs a name; `list` takes none.
- `preview` and `on` take `--filter`, `--query` or `--default`, as for a
  personal watch, and `--create suggestion|story`; `on` turns the rule on
  only with exactly the filter and intake of your own last preview of it,
  and the refusal names the preview to run. `--assign HANDLE` on `on`
  changes whom its Suggestions or Stories are for, never whose account it
  reads with. `--create` and `--assign` are refused on a personal watch
  before anything is sent.
- `on` of a rule another person holds prints the server's transfer
  warning, naming whose account its scans read with and that yours replaces
  it, before anything is saved; at a terminal it then asks, and `-y` confirms
  without asking. Without a terminal and without `-y` the command fails with
  that warning and every help line the server gave, then how to confirm, and
  nothing is saved. `off` and `remove` never move the account.
- `show` and `list` print what the server reports: on or off, the filter in
  force, the credential holder and their account state, the assignee, what
  the rule creates, whether a scan is running, the last scan with whose
  account it read and every Story, Suggestion and failed item with the
  tracker item each came from, each failure's whole Diagnostic, the scan
  failure the holder was alerted to, your own last preview, and every
  warning. Ordering (every named rule of the project before any personal
  watch) and the first-live-import-wins rule are the server's, as described
  above; the CLI decides none of them.

### Declared settings: `hashd connector <name> configure|status|check`

A connector declares the project settings that say **where** it points in
`CONFIG_FIELDS`. The declaration is the allowlist: these commands show and write
only declared fields, never another key in the section, and a field states
`sensitive=False` explicitly -- a secret cannot be declared, because credentials
go in your account, never in project settings. Each field is typed (`string`,
or `enum` with its `choices`). `required` means no operation works without it;
a field only some operations need lists them in `needed_for` (`references` --
resolving `@connector:ref`; `picker` -- searching or browsing for one; `notes`,
`events`, `checks`), so an optional mode stays configurable and each operation
says why it is unavailable: a ClickUp task or Azure work item referenced by id
resolves without the List or project the picker needs. `destination` marks the field your
account is stored for. A string field may carry a `pattern` the whole value
must match. Python (`re.fullmatch`) and Go (anchored) both apply it, so keep
it to anchored ASCII literals and character classes such as `^[0-9]+$`, and add
it to `tests/fixtures/connectors/pattern_samples.json`, which holds both sides
to the same answers. Values are read as the connectors' loaders read them:
trimmed, a blank one is absent, and a present `null` is invalid. A present
value that fails its pattern, its choices or its type is reported invalid,
never shown, and never replaced by an inherited one, and it blocks every
operation, since the loaders validate the whole section first; an absent
optional one blocks only what needs it. The host and the server both refuse a declaration that
breaks these rules. Nested settings (`lifecycle`, `events`, notes) are not
declared and stay on `hashd project config set`, except `events.subscribe`.

- `configure --set KEY=VALUE --unset KEY` (`PUT /connectors/config`) validates the
  whole request against the declaration, then writes it in one rewrite of the
  project's `config.yaml` under the project lock. `--unset` removes this
  project's value; a value inherited from system configuration still applies.
  With no flags it lists the settings (including any declared `list_source`
  lookup command without fetching values), and `events.subscribe` with the event
  types it accepts for a connector that declares any. It also accepts
  `events.subscribe`, the connector's event subscription
  ([Connector events](#connector-events-opt-in)).

  **Checked before it is written.** When the request sets or unsets a declared
  setting of a connector with `DOCTOR_CHECKS`, the server runs `check` on the
  settings the whole request would produce, before writing anything: an unset
  shows the inherited value that would apply, or none. The account is chosen
  as `check` chooses it -- yours, or the project's for a `"project"`
  connector, in solo and team mode -- for the destination those settings
  give, and the host is pinned there; the proposed values reach the
  connector's checks in the host request (`settings`) and are never written
  to try them. The whole check shares `timeouts.external_service_check`.

  | Check outcome                                                                                   | Save                                                                                                     |
  | ----------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
  | every check passed                                                                              | written                                                                                                  |
  | a failed check names a declared setting (`DiagnosticResult.setting`)                           | refused whole, `events.subscribe` included: the setting, the connector's report, "Nothing was written." |
  | anything else: a missing account, unreachable tracker, the deadline, a setting it needs unset  | written, and a Diagnostic in the response's `warnings` says it was saved without verification, and why |

  A request that changes only `events.subscribe`, or a connector without
  checks, is written without contacting the tracker.
- `configure --list <source>` (`GET /connectors/autocomplete?project=<p>&connector=<name>&list=<source>`)
  is the read-only lookup for live tracker choices declared by either a setting
  (`ConfigField.list_source`) or a watch/reference filter
  (`ReferenceFilter.list_source`). It cannot be combined with `--set` or
  `--unset`, and `--list` is not a `watch` or `status` flag. Multiple fields or
  filters may share one source name (for example, `tags_any` and `tags_all`
  sharing `tags`), independently of fixed `enum` `choices` and filter
  multiplicity. Settings discovery (`GET /connectors/status`) and watch
  capabilities (`GET /connectors/capabilities`) expose `list_source` metadata
  without calling the tracker. On explicit lookup, the connector's
  `LIST_CHOICES(project_dir, source) -> list[AutocompleteEntry]` runs under the
  acting account (personal or project, pinned to the project's destination in
  solo and team modes) and dispatches before the ordinary `IS_CONFIGURED` /
  search gate so a setting can be discovered before it is filled. Undeclared
  sources and refused connectors are refused before any tracker read, and
  Diagnostics propagate whole. Results are fetched fresh and complete with no
  ordinary search limits and are never persisted or cached. Live choices are
  advisory only: they do not restrict accepted values or alter fixed-enum /
  pattern validation, and manual entry (`--set KEY=VALUE`, `--filter KEY=VALUE`)
  always remains available if a source is unavailable or lookup fails.
- `status` (`GET /connectors/status`) reads only local facts: the declarations
  (asked with no project directory, so no connector code runs against the
  project), the configuration files, and whether **you** have an account for
  the destination. It reports the destination, your account, and per operation
  whether its settings are set and you have a credential -- not a remote health
  claim.
- `check` (`GET /connectors/check`) checks the settings, then runs the
  connector's own `DOCTOR_CHECKS` with **your** account, or, for a
  `"project"` connector (`ACCOUNT_KIND`), the project's account. Without that
  account the authenticated check is refused, in solo or team mode. The
  credential is bound to its destination:
  the request names the destination it was chosen for, and the connector host
  refuses before any check runs unless the connector, loading its
  configuration there (environment overrides included), still points there:
  its `ACCOUNT_DESTINATION` of its `REMOTE_SCOPE` is the account's destination
  (for GitHub, the issues repository's host). The doctor checks reached here
  only read; GitHub's reads the credential and the repository on the
  repository's own host (`gh api --hostname`), never `gh auth status`, which
  tests every account on every host.

  Each check reports what it read: a passed check says what it found (Azure
  Boards lists the project's work item types). A failed check names the
  declared setting (the connector's `DiagnosticResult.setting`) only when the tracker's answer
  confirms that value is refused or not visible to the account, and gives the
  complete values the account can see wherever the connector can list them.
  Any other failure (unreachable tracker, rejected sign-in, unreadable answer)
  names no setting: it leaves the settings unverified.

  | Connector     | A failed check names                                                                                                                       |
  | ------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
  | Azure Boards  | `project` on Azure's own does-not-exist answer, with the organization's projects; `work_item_type` when the project lacks it, with its types |
  | ClickUp       | `workspace_id` when the credential's Workspace list lacks it, with the Workspaces it lists                                                 |
  | Linear        | `team_key` when the workspace has no team the key can see by that key                                                                      |
  | Jira          | `project_key` on Jira's own 404 answer for the project                                                                                     |
  | GitHub issues | `repo` when GitHub answers 404 for the repository                                                                                          |
  | Figma         | `file_id` on Figma's own 404 answer for the file                                                                                           |

| Connector     | Your account                                                                                                                                                              | Destination                                  |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------- |
| GitHub issues | your account for the issues repository's host (`hashd connector login github --destination HOST`): an Issues token, or your forge login if you choose it; never the code repository's remote | `github.repo`                                |
| Jira          | your account (`hashd connector login jira --destination https://your-company.atlassian.net`)                                                                              | `jira.url`                                   |
| Azure Boards  | your account (`hashd connector login azure --destination https://dev.azure.com/ORGANIZATION`)                                                                             | `azure.organization_url`                     |
| ClickUp       | your account (`hashd connector login clickup --destination WORKSPACE_ID`)                                                                                                 | `clickup.workspace_id`                       |
| Linear        | your account (`hashd connector login linear --destination WORKSPACE`): a personal API key                                                                                 | `linear.workspace`                           |
| Confluence    | your account (`hashd connector login confluence --destination https://SITE.atlassian.net`): Atlassian email and API token; it declares no checks                          | `confluence.url`                             |
| Figma         | your account (`hashd connector login figma`): a personal access token                                                                                                     | none: every Figma account is for `figma.com` |

Note the order: `hashd connector status jira` lists your Jira accounts;
`hashd connector jira status` reports the project's Jira connector.

A connector that serves one place declares no destination field: its
`ACCOUNT_DESTINATION` names that place from no text, so `hashd connector login
figma` needs no `--destination`.

**Request reads.** The connectors above with your account
(GitHub issues, Jira, Azure Boards, ClickUp, Confluence, Figma) are read the same way
a check is: with **your** credential for the project's destination, pinned to
it. The account is chosen and the connector
started by one server function, `connectorCheckHost`
(`server/internal/api/connector_settings.go`), which every such read -- and
`hashd connector <name> check`, and a watch's or a story owner's read --
goes through. This covers reference search
(`GET /connectors/search`), preview, artifact download, the story-source
availability a picker and an import read (`GET /connectors/capabilities`),
autocomplete, and suggestion import. A capabilities read for one connector
evaluates only that connector, running only its callbacks with your account;
no other installed connector package is loaded. Without a usable credential of your own
the read is refused and
says how to connect one (`hashd connector login ...`); nobody else's account
is used instead. A request naming a connector that is not installed is
refused as unknown, listing the installed connectors, before any connector is
started. Under
your credential, the credential fields in `config.yaml` are not read at all, so
a malformed one there cannot affect it. Solo mode, a team of one, reads the
same way: each of these reads takes the installation person's own account for
the project's configured destination, and is refused without one. The
connector checks in `hashd doctor` read the same way too, in solo and team
mode: a personal connector with the person's own account, and a project
connector with the project's account.

Search, preview and autocomplete (`GET /connectors/autocomplete`) of a
connector whose cache strategy, as resolved for the project, is not live (Figma
under its conservative and standard profiles) read from and fill the project's
shared cache, `.cache/<connector>` (or the workstream's snapshot of it), exactly
as a read without an account does: an item one person or read fetched is reused
by the next, and the connector's own freshness rule decides when it is fetched
again. Its cached listings and cache-only reads are answered from that cache. A
returned file is read from the project, of its stated size and SHA-256. The
connector host makes the choice once per read and its answer reports it, so the
cache the connector writes and the place the server reads returned files from
always agree. The deployment mode plays no part in it.

A live connector's search, preview and autocomplete (Jira, GitHub, Figma under
its aggressive profile) use a cache private to that one request, under the
project's `.private-reads/`: nothing is read from or written to a cache other
users share, a returned file is read only from that request's cache (a regular
file, of its stated size and SHA-256), and the cache is removed when the
request ends. Autocomplete is never answered from a shared cache: a connector
that takes your own account completes from its `SEARCH_REFERENCES` (Step 7).
When `GET /connectors/autocomplete` carries the optional `list=<source>` query
parameter, it instead fetches complete, fresh choices from the connector's
`LIST_CHOICES` for that declared setting or watch-filter source (without using
the shared cache or applying ordinary search limits), leaving ordinary
reference autocomplete unchanged. A
cached listing (`@jira:issues`, `@github:issues`) and a cache-only read are
refused, since a shared cache holds what other users fetched. A server that
stops mid-request can leave that request's directory behind; nothing removes it
yet. The directory's file modes separate nothing between Hashd users, who share
the server's OS account: the boundary is that no shared read path reaches it.

**Planning reads as the story's owner.** In solo and team alike, the
references a planning or PM attempt or a tracker link captures for a story (its
typed `@connector:` references and attached items) from a connector that takes
your own account are read with the account of whoever owns the story at that
moment -- on a single-user server, the server owner when the story has none --
so a reassignment carries through to the next attempt, and the connector's
capabilities are answered through that owner's account too. The read uses the
cache search and preview use -- the shared one for a connector whose cache
strategy is not live, otherwise one private to the attempt; what it returns is
copied into the story's captured inputs and a private cache is removed. Nothing is
read with another user's account instead. An unassigned story, or an
owner with no account stored for the project's configured destination, fails
the attempt once, without retrying, with the reason and how to fix it.

**Implementing agents read the story's stored copies.** The latest captures of
its live linked items are verified and delivered into the run directory, with
read grants. No connector is called, and no account or shared cache is consulted.
The implement prompt stays as written: guidance, findings, answers and diffs
are not expanded, and failed-reference placeholders are never injected.

**Chat reads a reference as any read does, and keeps what it returns.** A
reference such as `@jira:KEY` in a new chat message is read as every other user
read is, in both modes: with the sender's own account, or the project's for a
project connector, each returned file verified. Each file is kept with the
conversation; the turn's prompt names the kept copy and its launch delivers it
whole, within the forwarding delivery limit. Later turns, a rebuilt agent and
`get_conversation_file` reach the same copy. A rebuild asks no connector: an
earlier reference is answered from what its message kept, and a message
written before chat kept its reads stays as authored text.

Not yet covered:

- Connector caches written before this change, and by solo mode, are not purged;
  implementation still unfolds references from the shared caches.

### Presentation: name, icons, About, sign-in

Every client shows a connector from what it declares, the same way for every
connector, so no client and no part of core names one. The host loads and
checks these at discovery and serves them in `capabilities`, with no project:

- `DISPLAY_NAME`: a short name ("Jira"). Without it, the connector's name.
- A `ConfigField`'s `label`: what a person reads ("Site URL", "Default
  project"); the key is what `config.yaml` holds, and clients show it only
  where raw keys belong (Advanced). Without one, the host derives it from the
  key ("project_key" -> "Project key", "file_id" -> "File ID"). Write the
  `description` for the person filling the field in.
- `ICON_LIGHT` / `ICON_DARK`: SVG files in the connector's own package, drawn
  on light and on dark backgrounds; either alone serves both. Clients draw them
  as images, never inline, so an icon cannot run script. A plain file name only.
- `ABOUT`: a markdown file in the package. Say what the connector does, what a
  person needs, and what it reads and writes. Clients render it without raw HTML.
- `ACCOUNT_KIND`: required. Exactly one of `"personal"` (each person signs in
  with their own account) or `"project"` (the project's administrator sets one
  account the project uses). The project's administrator -- in team mode a
  user with the server's owner or admin role, in solo mode the install's
  operator -- sets or replaces that account for the selected project with
  `hashd connector login <connector> --project-account`, and removes it with
  `hashd connector logout <connector> --project-account [--destination
  <listed destination>]`. The account is set where the project's settings
  point the connector, so login takes no `--destination` and is refused, with
  how to configure the project, when the project points it nowhere. It
  follows `login`'s method, field and secret rules, piped secrets included,
  except that a forge login, a person's own, is neither offered nor accepted.
  Logout without `--destination` removes the account at the current
  destination; with one, it removes an account the project still holds at a
  destination it no longer points at. Anyone who can read the project sees the
  account in both status reports: `hashd connector status`, in a project, adds
  a "Project accounts" block after your own accounts (outside any project it
  lists only yours), and `hashd connector <name> status` prints it in place of
  the "Your account" line. Each prints `Project account: <connector>, set by
  <who> on <date>`, or that none is set and who may set it on this server, and
  each account left at a destination the project no longer points at on its own
  line naming that destination. When the project's destination cannot be
  resolved -- a setting missing, or the connector host unavailable -- it says so
  and lists every stored account only as stored, since which one is in use is
  unknown. Who set it is the server's wording: a removed
  user is marked `(removed)`, and an account set on a single-user install reads
  "the operator". `hashd connector status <name>` on a `"project"` connector
  reports this instead of a refusal, with any account of yours still
  stored there from before. The connector's Web page and the TUI Settings
  "Project accounts" rows (under Project > Connectors) show the same record and, for someone the server
  offers it to, set, replace and remove it. Signing in to a `"project"` connector
  without `--project-account` is refused with these commands, and no account
  of yours stands in for it.
  Every read, search, autocomplete, check, tool, note and event of a `"project"` connector uses that account for the project's configured destination, pinned to it, in solo and team mode; without one it is refused with who may set it and `hashd connector login <connector> --project-account`. Chat does not read a `"project"` connector.
  `hashd connector <name> check`,
  `hashd connector <name> status`, `hashd doctor` and the connector overview
  use the project's account for the destination the project points at, in
  both modes; with none there, or one that cannot be opened, they say so,
  naming who may set it and `hashd connector login <name> --project-account`.
  A person's reference search, preview, download and autocomplete of a
  `"project"` connector, and the capabilities that pickers and suggestion
  import read, also use that account, in both modes, with a cache private to
  the request; with none, each is refused for that reason, and the picker and
  import show the reference action unavailable with it. Every connector also declares at least one method
  in `LOGIN_METHODS`. A connector that declares no kind, any other value, or no
  sign-in method is refused. It offers no reads, searches, autocomplete, tools,
  note or event delivery, sign-in or configure, and `hashd connector status`,
  `hashd connector <name> status`, `hashd connector <name> check`,
  `hashd doctor` and the Web connector settings show the reason and the fix,
  which is one of:
  - `it declares no ACCOUNT_KIND; declare ACCOUNT_KIND = "personal" or ACCOUNT_KIND = "project" in its package`
  - `ACCOUNT_KIND is <value>, not "personal" or "project"; declare exactly one of them in its package`
  - `it declares no LOGIN_METHODS; declare at least one sign-in method, with no fields if the connector needs no credentials`
- `LOGIN_METHODS`: the ways a person signs in to the destination. Each method's
  fields are one complete credential set, stored and handed to the connector
  under exactly those keys, so a connector's `CREDENTIAL_MODES` should be
  derived from it (the bundled ones are). A method may declare no fields: it
  is for a connector that needs no credentials, such as a public feed or a
  logger. Signing in with it asks for nothing and stores no secret, but it
  records the account, and that account is what lets the connector be used. A
  method with fields still needs at least one secret field. A secret is never
  shown back and never has an example. A
  field's `pattern` is a full-match regular expression a value must satisfy
  (ClickUp's personal token starts with `pk_`), checked before the account is
  stored; say it in words in the field's `description`. Both languages apply
  it, so the `CONFIG_FIELDS` pattern rules hold here too: keep to the shared
  subset and add it to `pattern_samples.json`. A `help_url` must be
  https. A method with `forge_login` offers the person's forge login for the
  destination host instead of a credential of its own: it has one secret
  field, which is filled from the forge token when the connector is used, and
  it is offered only to someone with a forge login stored there; nothing of it
  is stored with the account. Its `ACCOUNT_DESTINATION` must answer a forge
  host. Because any connector can declare one, Hashd describes that method
  itself instead of showing the connector's own description. Static forge
  tokens carry the warning that they can also push code and merge pull requests.
  With `forge_login_resource`, the method instead acquires that resource from
  the person's renewable destination binding, which is then its only
  credential, as it is Git's. Without a binding it takes only a stored forge
  token the forge backend recognizes as an access token its sign-in would
  issue for that resource's permissions (an Azure DevOps Entra access token),
  never a PAT, read on each use.
  Azure Boards declares `azure_boards`, delivered as `access_token`.
  Project accounts cannot use either forge-login method. The server's account store, its CLI (`hashd connector login`)
  and the Web page all read a connector's `LOGIN_METHODS`, and none names a
  connector.
- `ACCOUNT_DESTINATION`: required, along with a
  `CONFIG_FIELDS` field marked `destination`. A function from what a person
  typed (a site URL, a workspace ID) to the destination their account is stored
  for. Applied to what `REMOTE_SCOPE` reports, it must give the same answer:
  that is how an account is found for every project at that destination, and
  what the host checks before your account is used. For most
  connectors the two are the same string; one account may also cover many
  scopes (GitHub: the host, for every repository on it). Raise
  `ValueError` with a message written for the person on anything that is not a
  destination. It must be pure -- no network, no project -- because the server
  asks it whenever it resolves a destination (`account_destinations`, one host
  call for every connector asked about) and keeps the answers briefly.

- `NOTES_MARKDOWN`: `True` when the comments its `SYNC_BACKEND` posts render
  Markdown, so what Hashd adds to a note (an attribution) is escaped as
  Markdown there.

- `NATIVE_QUERY`: the label of the connector's own query language, a
  non-empty string ("WIQL query") shown where a query is entered. A search of
  a connector that declares one may carry a single native query, which
  reaches the tracker unparsed and with no project-scope clause added: the
  query a person wrote is the whole query. A connector that declares none
  refuses one, and a native query is never combined with the declared
  filters or with search text; it pages through the same cursor as any
  search.

- `ITEM_REFERENCE`: called with the project directory and what a person typed
  or pasted, it returns the argument `ARTIFACT_RESOLVER` takes for the one item
  the text names: the item's id, or its web address at the configured
  destination. Text that names no item of this connector is a `ValueError` whose
  message says what it takes; the tracker is not asked. A form that has to be
  read to say which item it names raises `ItemUnreadable` when that read fails.
  A connector without `ITEM_REFERENCE` offers no lookup by number or link.
- `ReferenceAction.orders`: the orders the tracker itself applies to a whole
  listing, across pages. The first has key `""` and is what a search without an
  order returns. `SEARCH_REFERENCES` receives any other as the keyword `order`,
  and its cursor belongs to that order. An order that would sort only the loaded
  page is not declared.
- `ReferencePage.facts` and `ResolvedArtifact.facts`: one `ItemFacts` per item,
  what it is now in the tracker's own words: type, state, assignee and last
  change (RFC 3339). `None` is a fact the tracker does not supply, `""` its own
  empty value, such as nobody assigned. Facts are display only: they are never
  part of an item's identity, and a capture does not store them.
- `ReferenceFilter`: beside `key` and the one-line `label`, a filter may give a
  short `name`, its fixed `choices`, `date` for one YYYY-MM-DD, `rare` to be
  listed last, `alone` when nothing else runs with it, `needs` for the filter it
  cannot run without, and `value_of` for the shown item value it takes exactly
  as shown (`type`, `state`, `assignee`, `tags`, or an `ItemAttribute` label).
- `WATCH_DEFAULT`: the filter a watch of a person's own not-done work in the
  tracker opens on, and an import picker's "My work", written only in the connector's declared filter keys
  (`ReferenceAction.filters`). The value `me` means the reading account's
  own user. A connector whose default depends on project settings declares a
  callable of the project directory instead of a dict. The host checks it
  like `ReferenceIntake.default_filters`: a default naming an undeclared
  filter, an empty or blank value, or several values on a single-value
  filter is the connector's defect. The default then reads as not declared,
  `capabilities` reports the reason as `watch_default_problem`, and a watch of
  the connector is refused with it; its reference action, and so its picker
  and imports, are unaffected.

- `CREATE_STORY`: called with the project directory, it returns an
  object whose `find_or_create(story)` finds the tracker story carrying
  `story.stamp`, else creates it as the fixed view (`TrackerStoryContract`:
  title, problem, criteria, the line naming the hashd story and its link), and
  returns its native id and whether it created it. The host's `create_story`
  verb calls it behind the same gates as a write (`MODIFIES_EXTERNAL`,
  configured, a readable destination). Settings only creation needs declare
  `needed_for: create`.

- `CREATE_STORY_PARENT = True`: its `SYNC_BACKEND` has
  `link_parent(external_id, target_id)`, which puts item `external_id` under
  item `target_id`, and `link_dependency(external_id, target_id)`, which
  records that `external_id` comes after `target_id` (#4417). Each reads the
  item's relations first and adds the relation only when it is missing, so a
  repeat writes nothing. They reach it through `sync_apply` as the `SyncWrite`
  ops `link_parent` and `link_dependency`, which carry `target_id`; the host
  refuses either op to a connector that does not declare this. `capabilities`
  reports it as `can_create_story_parent`, and the host adds one setting to
  the connector's declared settings for it: **Create child work items**
  (`create_children`, `true` or `false`, unset is `false`), so it is shown
  and written wherever the connector's other settings are (`hashd connector
  <name> configure --set create_children=true`, the connector's Web page,
  the TUI Project Configuration) and offered for no connector that cannot
  link items.

  With the setting on, an approved Arc's children get items in that tracker
  linked under the Arc's item: after the Arc decision applies, each child
  not yet linked there runs the existing tracker link (find, else create,
  then link), in every tracker the Arc is linked in whose setting is on.
  Once every link has ended, hashd writes the relations in each of those
  trackers from its own facts, one tracker at a time and one write after
  another: every child linked there, before the approval or by it, under the
  Arc's item, and each child after each sibling linked there that it directly
  depends on, each written once on the child's item. Then the children are
  released into planning. A person's own link writes no relation. A tracker
  where the Arc's item is at another destination than the tracker's current
  one gets no child created or related, and the Arc says so. Each link
  records its outcome on its child as the `tracker_link` result for that
  tracker, once, and a child whose relations were not all written gets a
  failed one naming each; a failure in one tracker leaves the others in
  place and does not hold back planning, and a link that could not start, or
  trackers that could not be read, is recorded the same way. A child whose
  link failed is linked by the person (`hashd story link <child> --tracker
  <name>`, or Link on Web and in the TUI); a missed relation is added in the
  tracker itself. Nothing retries on its own.

A stored account reaches the connector as the caller credential source:
`HASHD_CONNECTOR_CREDENTIAL_SOURCE=caller` and `HASHD_CONNECTOR_CREDENTIALS`, a
JSON object of credential field to value. A connector whose config loader uses
`hashd_client.connector_env.resolve_connector_env` takes its credential fields
only from that set, never from `config.yaml` or the environment, so it needs no
variable names of its own for them. With no account handed over, every
credential field is empty. A credential field left in `config.yaml` is ignored
and does not fail the load. One whose tool reads its own credential (GitHub
runs `gh`) calls `connector_env.caller_credentials` and hands the tool exactly
that set, and never lets it fall back to a login on the machine. The server scrubs each
handed-over value from the host's output. A host handed an account loads only
the named connector's package (`HASHD_CONNECTOR_LOAD`, its name and
distribution), so no other connector's code runs beside the account, and a
request there naming any other connector is answered unknown.

Each stored-credential call opens the current personal or project account fresh
when it runs. When the remote service refuses that credential — as judged by the
connector through `connector_env.annotate_auth_failure` and carried on the host
response as `credential_refused`, distinct from ordinary permission denials such
as HTTP 403 or missing scopes — `connectors.Client.Call` stops the call without
retrying or switching accounts and returns one `Diagnostic` naming the
destination and actual account owner (or the project, destination and who set
its project account), with the matching sign-in command (`hashd connector login
<connector> --destination ...` or `hashd connector login <connector>
--project-account --project ...`) and the connector's redacted output as detail.

That refusal is recorded on the personal or project account row for that
destination (`refused_at` and `refusal_explanation`) and surfaces in `hashd
connector status`, `hashd connector <name> status` and `hashd doctor`. The
record is informational: later calls still open and try the stored credential,
unrelated failures leave it unchanged, and it clears when a call using that
credential succeeds or when the credential is replaced or removed (which starts
no work).

**Stored account expiry.** Storing a personal or project account learns the
earliest expiry readable from the secret fields of the sign-in method it was
stored with: each secret field's JWT `exp` claim, read unverified. A field that
is not secret is never read for one, a value that is not a readable JWT gives
none, and nothing asks the connected service. Each successful store is a fresh
registration: its storage time (`created_at`) starts a new interval and its
learned expiry replaces the previous one, or clears it when none was learned.
A refused store leaves the account, its storage time and its expiry as they
were. An account stored before hashd learned expiries has none until it is
stored again, with `hashd connector login <connector> --destination
<destination>` (Web Replace account, or the TUI sign-in form) for your own, or
`hashd connector login <connector> --project-account` for the project's; hashd
never decrypts a stored account to find one.

An account that signs in with your forge login stores no expiry of its own. It
shows the expiry of the stored forge token serving it now, chosen as its
sign-in chooses one (`forge_login` above): without `forge_login_resource`, the
token stored for the destination host; with it, the pasted access token at the
organization key when no renewable binding is there. A renewable binding, and a
missing or unsuitable token, give no date. Replacing or removing that forge
token changes what the account shows, and changing the account's sign-in
method to a credential of its own shows that credential's. When the serving
token is close to its expiry or past it, the account's uses sentence also names
the `hashd forge login` command that replaces it.

`GET /connectors/accounts` serves a known expiry on each of your accounts, on
each project account at the current destination and on each one at another
destination, as `expires_at` (RFC 3339 UTC) with the server's `expiry_state`,
by the forge tokens' rule (docs/FORGES.md, **Stored token expiry**): `in_date`,
`close_to_expiry` for the final 10% of the interval from storage to expiry, and
`expired` at and after it. An unknown expiry is omitted. `hashd connector
status` lists it beside the update or set time ("expires", "expires soon",
"expired"); Web Settings > Connectors > Your accounts, the connector page's
project account section and the TUI tracker watch rows and Project accounts
screen show it as Settings > Forge does. It is display and warning information
only: account status, refusals and their recovery commands are unchanged by it.

Files are capped at 16 KiB, and must ship in the package
(`[tool.setuptools.package-data]`). An unusable declaration is logged and left
out rather than shown half-working. The package name and version come from the
distribution that provides the entry point.

### Integration points

| File                         | What                                                        |
| ---------------------------- | ----------------------------------------------------------- |
| `commands/doctor.py`         | Runs `DOCTOR_CHECKS` for configured connectors              |
| `lib/ref_resolver.py`        | Dispatches `@connector:ref` to `ARTIFACT_RESOLVER`          |
| `lib/agents_config.py`       | Injects MCP config for `TOOLS` into agent commands          |
| `server/api/autocomplete.go` | REST endpoint for TUI autocomplete (caller's own account)   |

---

### Connector events (opt-in)

A connector can act on committed Hashd facts about a story it is attached to,
or about the whole project.
It declares `EVENT_HANDLER` and `EVENT_TYPES`. A project then subscribes the
connector by name, in the connector's own section:

```yaml
azure:
  events:
    subscribe: [requirements_approved, workstream_ready_to_merge]
```

`hashd connector azure configure --set events.subscribe=requirements_approved,workstream_ready_to_merge`
writes that list, refusing any type the connector does not declare in
`EVENT_TYPES`; `--unset events.subscribe` removes only the subscription.
`hashd connector azure status` shows the subscription in force, as delivery
reads it, and `--json` carries it as `event_subscriptions` beside the declared
`event_types`; a connector that declares no event types shows nothing about
events.

Nothing is sent until a project subscribes. Subscribing to events does not
change notes: a milestone subscribed as an event is also still documented as a
note, unless notes are switched off.

**Types.** These are the note milestones: `requirements_approved`,
`story_edited`, `clarification_answered`, `workstream_ready_to_merge`,
`workstream_changes_requested`, `workstream_merged`, `workstream_pr_link`,
`workstream_plan` and `gate_age_crossed`.
`workstream_changes_requested` is a note as well as an event, subscribed under
`workstream_changes_requested`; it is in the default note kinds, and
`outbound_notes.events` and `outbound_notes.enabled: false` govern its note
separately from `events.subscribe`. Its note names the story and the
workstream, says the pull request's review requests changes, and includes the
PR link when one is stored. It is announced when the PR watch newly records a
changes request that it dates at the PR's current head; an undated request, an
operator reject, a failed internal review or another merge blocker announces
nothing, and announcing does not move the workstream. Each occurrence is keyed
by the recorded request (PR, head and requesting reviewers), so it is delivered
once per attachment per recorded request: a re-observation or replay delivers
nothing new, while a new head or a different reviewer set delivers again. `workstream_plan`,
whose event carries the plan as `plan`, is the plan a workstream's breakdown wrote, its
micro-commits as stored, posted when it is made and again only when a later
breakdown, whole or partial, replaces it, marked replacing.
`gate_age_crossed`, whose event carries `gate`, `level` and `wait`, is triggered by each
amber or red crossing the housekeeping sweep records for a story waiting at a
hashd gate, and its note names the story, the gate, the level and the wait at the crossing in days and hours, ending with the story's Web page when
`web.public_url` is a non-loopback address, else the story and project in
plain text. The note is posted only to linked items of connectors that can write and
declare `CanCreateStory` (Jira, Linear, GitHub Issues, Azure Boards and
ClickUp today), written with the story owner's account, and keyed by the gate
occurrence and level, so amber and red are two notes and neither is posted
twice. When hashd cannot read which connectors declare `CanCreateStory`, no
gate-age note is posted. It is default-on and switchable through
`outbound_notes.events` and `outbound_notes.enabled: false` like the other
note kinds; Slack and Telegram alert settings do not affect it. The
`workstream_ready_to_merge` note carries the final review as recorded: its
verdict and the reviewer's summary. A note is never cut; one the tracker
refuses is a failed note on the story, whole. Four more types are events
only, never notes:

- `story_implemented`: the story reached implemented. This happens
  automatically once every workstream it owns has finished, or when an
  operator marks it implemented.
- `story_abandoned`: the story was closed, cancelled, or abandoned.
- `story_closed_by_person`: a person closed the story. Either an operator
  closed it with a reference
  (`hashd close <story> --ref <ref> --reason "..."`), because its work landed
  outside Hashd or no change was needed, or Hashd's merge archive closed it
  because a person merged its PR on the forge (`forge_merge` is `"true"`).
- `workstream_started`: the story's workstream moved into implementing for the
  first time. It is published once per workstream, and later returns to
  implementing publish nothing.

`story_implemented`, `story_abandoned` and `story_closed_by_person` are
terminal, so each happens at most once per story. Unlike the workstream
milestones, they speak for the whole story. An unknown name is
ignored with a warning. A type the connector's `EVENT_TYPES` does not declare is refused at
delivery, and the refusal goes to the server's log.

**Lifecycle events.** A connector can also subscribe to these. Each comes from the state change or record hashd just committed, and none is a note.

| Event | When | Facts besides `title` |
| --- | --- | --- |
| `suggestions_found` | a discovery finished | `count` |
| `suggestion_changed` | a suggestion was claimed, dismissed, restored, done or deleted | `suggestion_id`, `status` |
| `story_created` | a story was created, by a split too | `status` |
| `story_drafted` | its draft is ready to approve | `status` |
| `story_planning_failed` | planning or an edit failed | `status`, `reason` |
| `question_asked` | an agent asked a question | `question_id`, `question_kind` |
| `story_arc_proposed`, `story_arc_approved` | an Arc proposal waits for a person; it was approved | `summary`; `status` |
| `story_split` | the story was split | `reason` |
| `story_replanned`, `story_reopened` | it went back to planning; it was reopened | `status`, `reason` |
| `commit_landed` | a micro-commit was committed | `commit`, `summary` |
| `review_finished` | the final review ended | `verdict`, `summary` |
| `workstream_waiting` | it waits for a person's review or a decision on concerns | `from`, `status`, `reason` |
| `run_failed`, `run_stopped` | a run failed; it was cancelled or interrupted | `run_id`, `stage`, `reason` |
| `workstream_merge_gate_failed`, `workstream_merge_conflict` | the merge gate failed; the branch conflicts | `from`, `status`, `reason` |
| `workstream_pr_approved`, `workstream_pr_closed` | the PR was approved; it was closed unmerged | `from`, `status`, `reason` |
| `workstream_reset`, `workstream_replanned`, `workstream_reopened` | the work was reset, replanned or reopened | `from`, `status`, `reason` |
| `repository_added`, `repository_removed` | the project's repositories changed | `repository` |

**The whole project.** A connector that declares `PROJECT_EVENTS = True` gets each subscribed event once for the project, whether or not the story has an attached item. `external_id` is then empty, `connection_id` is the project's configured destination, and `story_id` is empty for an event of no story. Any other connector gets an event once per attached item, so suggestion and repository events never reach it.

**Live events.** A connector that declares `EVENT_LISTENER = factory`, `(project_dir)` returning an object with `on_event(event)`, can be subscribed to `live`. Hashd then runs it in one long-lived process and hands it every event `/events/stream` sends for the project, except those meant for one person. It starts at the project's next event, and starts again after it stops. It is given no account: act on a tracker from `EVENT_HANDLER`. A live event lost to a slow or stopped listener is not sent again. What the listener prints goes to the server's log.

**Default tracker behavior.** Subscription is still required. The default
work-start milestone is `requirements_approved`. Existing `workstream_started`
support and its connector mappings remain available. These defaults use the
existing lifecycle settings as overrides; no new keys are needed.

| Event | Azure Boards | ClickUp | GitHub Issues | Jira | Linear |
| --- | --- | --- | --- | --- | --- |
| `requirements_approved` | InProgress; override: `azure.lifecycle.requirements_approved`. Missing default category: successful no-op; ambiguous states require `.states`. `{to: [...]}` sets explicit target states instead, optionally restricted by `from: [...]`. | Unchanged; override: `clickup.lifecycle.<list id>.requirements_approved` (`to` / `from`). | Unchanged, no default label; override: `github.lifecycle.labels.requirements_approved`. | Sole offered `indeterminate` destination, only from `new`; override: `jira.lifecycle.requirements_approved` (`to` / `from`). Zero targets: successful no-op; several distinct remaining targets: refusal. | Unchanged; override: `linear.lifecycle.<team key>.requirements_approved` (`to` / `from`). |
| `workstream_pr_link` | InProgress; override: `azure.lifecycle.workstream_pr_link`. Missing default category: successful no-op; ambiguous states require `.states`. `{to: [...]}` sets explicit target states instead, optionally restricted by `from: [...]`. | Unchanged; override: `clickup.lifecycle.<list id>.workstream_pr_link` (`to` / `from`). | Unchanged, no default label; override: `github.lifecycle.labels.workstream_pr_link`. | Sole offered `indeterminate` destination, only from `new`; override: `jira.lifecycle.workstream_pr_link` (`to` / `from`). Zero targets: successful no-op; several distinct remaining targets: refusal. | Unchanged; override: `linear.lifecycle.<team key>.workstream_pr_link` (`to` / `from`). |
| `workstream_ready_to_merge` | Resolved; override: `azure.lifecycle.workstream_ready_to_merge`. Missing default category: successful no-op; ambiguous states require `.states`. `{to: [...]}` sets explicit target states instead, optionally restricted by `from: [...]`. | Unchanged; override: `clickup.lifecycle.<list id>.workstream_ready_to_merge` (`to` / `from`). | Unchanged, no default label; override: `github.lifecycle.labels.workstream_ready_to_merge`. | Sole offered `indeterminate` destination, only from `new`; override: `jira.lifecycle.workstream_ready_to_merge` (`to` / `from`). Zero targets: successful no-op; several distinct remaining targets: refusal. | Unchanged; override: `linear.lifecycle.<team key>.workstream_ready_to_merge` (`to` / `from`). |
| `workstream_merged` | Resolved; override: `azure.lifecycle.workstream_merged`. Missing default category: successful no-op; ambiguous states require `.states`. `{to: [...]}` sets explicit target states instead, optionally restricted by `from: [...]`. | Unchanged; override: `clickup.lifecycle.<list id>.workstream_merged` (`to` / `from`). | Unchanged, no default label; override: `github.lifecycle.labels.workstream_merged`. | Sole offered `indeterminate` destination, only from `new`; override: `jira.lifecycle.workstream_merged` (`to` / `from`). Zero targets: successful no-op; several distinct remaining targets: refusal. | Unchanged; override: `linear.lifecycle.<team key>.workstream_merged` (`to` / `from`). |
| `workstream_changes_requested` | No default; an unmapped subscribed event is refused; set `azure.lifecycle.workstream_changes_requested` (`{category: InProgress}`, the only category allowed, or `{to: [...]}` optionally restricted by `from: [...]`). The only event whose move may go back; `Completed` and `Removed` items are never touched. | Not adopted; refused as undeclared if subscribed. | Not adopted; refused as undeclared if subscribed. | Not adopted; refused as undeclared if subscribed. | Not adopted; refused as undeclared if subscribed. |
| `story_implemented` | Completed; override: `azure.lifecycle.story_implemented`. Missing default category: successful no-op; ambiguous states require `.states`. `{to: [...]}` sets explicit target states instead, optionally restricted by `from: [...]`. | Sole closed/done status; override: `clickup.lifecycle.<list id>.story_implemented` (`to` / `from`). Zero targets: successful no-op; several targets: refusal. | Close as completed; override: `github.lifecycle.close`. Labels are optional via `github.lifecycle.labels.story_implemented`. | Sole offered `done` destination; override: `jira.lifecycle.story_implemented` (`to` / `from`). Zero targets: successful no-op; several distinct remaining targets: refusal. | Sole `completed` state of the issue's team; override: `linear.lifecycle.<team key>.story_implemented` (`to` / `from`). Zero targets: successful no-op; several targets: refusal. |
| `story_abandoned` | Removed; override: `azure.lifecycle.story_abandoned`. Missing default category: successful no-op; ambiguous states require `.states`. `{to: [...]}` sets explicit target states instead, optionally restricted by `from: [...]`. | Sole closed/done status, the same as implementation because ClickUp has no abandoned status type; override: `clickup.lifecycle.<list id>.story_abandoned` (`to` / `from`). Zero targets: successful no-op; several targets: refusal. | Close as not planned; override: `github.lifecycle.close`. Labels are optional via `github.lifecycle.labels.story_abandoned`. | Offered `done` destination named Won't Do (case-insensitive), otherwise sole offered `done` destination; override: `jira.lifecycle.story_abandoned` (`to` / `from`). Zero targets: successful no-op; several distinct remaining targets: refusal. | Sole `canceled` state of the issue's team; override: `linear.lifecycle.<team key>.story_abandoned` (`to` / `from`). Zero targets: successful no-op; several targets: refusal. |
| `story_closed_by_person` | Unchanged: no default move, a successful no-op. Mapped by `azure.lifecycle.story_closed_by_person` (`{category: Completed}`, the only category allowed), it moves to Completed; ambiguous states require `.states`. Or `{to: [...]}` names explicit target states, optionally restricted by `from: [...]`. | Unchanged: no default move, a successful no-op. Mapped by `clickup.lifecycle.<list id>.story_closed_by_person` (`to` / `from`), it moves to that closed/done status. | Left open: no default close. Closed as completed only when `github.lifecycle.close` names it. Labels are optional via `github.lifecycle.labels.story_closed_by_person`; a label alone does not close. | No inferred move; an unmapped subscribed event is refused; add `jira.lifecycle.story_closed_by_person` (`to` / `from`) with a done-category `to`. | Unchanged: no default move, a successful no-op. Mapped by `linear.lifecycle.<team key>.story_closed_by_person` (`to` / `from`), it moves to that completed or canceled state. |

An equivalent default the tracker cannot express succeeds without a write;
an explicitly configured move that cannot be made is refused. In Azure, set
`azure.lifecycle.<event>.states` to select among several states in the target
category; an unavailable category named by an override is refused. Azure also
takes `azure.lifecycle.<event>: {to: [state names]}`: the first listed state the
item's type has, by exact name, with no category fallback; none available is
refused, naming the item, its current state and every target, with no move
attempted. An optional `from: [state names]` allows the rule only from those
current states, matched exactly against the item as read for that delivery
(`[]` allows none; without `from`, any state); any other state is refused,
naming the item, its current state and every configured source, with no move
attempted, so a card moved by hand is left where it is and the refusal is
logged. For example, `workstream_ready_to_merge: {to: [Code review], from: [Doing]}`
moves within InProgress and `workstream_changes_requested: {to: [Doing], from: [Code review]}`
moves back. Azure moves set work-item states, not board columns.

Azure moves go forward across state categories, and finished items
(`Completed` or `Removed`) are never edited or reopened by any rule; Azure
explicit `to` moves may also move within a category, but leave an item in a
state mapped to a later milestone alone successfully, without a write or a refusal. The order is `requirements_approved` < `workstream_started` <
`workstream_ready_to_merge` < `workstream_pr_link` < `workstream_merged` <
`story_implemented` = `story_abandoned` = `story_closed_by_person`. The map uses
configured moves or their defaults to select targets for the item's type,
ignoring each milestone's `from`; a shared state counts for the latest milestone,
and a state no milestone selects is not judged. For unfinished items, the
delivery's own explicit `from` precondition is checked before target selection
and the milestone check: an excluded current state is refused and logged,
even at a later milestone. `workstream_changes_requested` is the only exception:
its move may go back within or across categories, as `from` allows.
Azure ranks state categories for every other move; configured ClickUp and Jira moves rely on the operator's
`from` / `to` mapping to define progression. For an unmapped `story_implemented`
or `story_abandoned`, ClickUp uses the List's sole `closed`/`done` status by
default. Linear uses the issue's team's sole `completed` state for
`story_implemented` and sole `canceled` state for `story_abandoned`, and relies on
the operator's `from` / `to` mapping, keyed by that team, for every other move. GitHub adds
milestone labels, never
removing or ranking them. Only the story's own terminal events finish an item;
a workstream milestone never does. Before terminal writes, including GitHub
labels, `attachment_shared: "true"` leaves the item alone, `"false"` permits
the action, and an absent or invalid fact is refused. The fact is a delivery
snapshot from this project's records, with the limits described below.

GitHub supplies no default labels: they belong to the repository and must
already exist there. An absent `github.lifecycle.close` enables the
`story_implemented` and `story_abandoned` closes; `story_closed_by_person` has
no default and closes an issue, as completed, only when an explicit list names
it. An explicit list, including `[]`, is authoritative. **Compatibility:** a
subscribed `story_implemented` or `story_abandoned` with a label and no close
list now also closes; `close: []` preserves label-only behavior. A
`story_closed_by_person` label with no close list does not close. Unmapped
non-terminal events succeed without edits.

Jira defaults resolve only currently offered transition destinations: the four
non-terminal defaults move only from `new` to `indeterminate`, and the two
terminal defaults target `done`, preferring a case-insensitive Won't Do for
abandonment. The first offered transition to one eligible destination is used;
duplicate transitions to the same destination are not ambiguous. No eligible
destination means delivery succeeds without writing; several distinct remaining destination
names refuse with every offered choice and the `jira.lifecycle.<event>` setting.
Explicit `to` / `from` mappings take precedence and retain their validation.
Done issues are always untouched. **Existing unmapped subscriptions now use
these defaults instead of refusing**, with no subscription changes.
`workstream_started` and `story_closed_by_person` still require mappings.

**The event.** The host verb is `deliver_event`. Each event carries:

- `type`, `occurrence` and `occurred_at` (when it was published, just after
  the commit);
- the story, the workstream, and the attached item (`external_id`,
  `connection_id`);
- `facts`: the title, and the link where there is one. `story_closed_by_person`
  also carries its closure, whole: `reason`; `reference_form` (`pr`, `commit`
  or `story`) and `reference_value`, the reference as recorded; `forge_merge`,
  `"true"` when a person's merge on the forge closed the story and `"false"`
  otherwise; and, for a `pr` reference, the PR's page as its `link`.
  `story_implemented`, `story_abandoned` and `story_closed_by_person` also
  carry `attachment_shared`: `"true"` when another story in this project, not
  yet in a terminal state, is attached to the same remote item (same
  connector, `connection_id` and `external_id`), and `"false"` when none is.
  It is absent when it could not be read; treat that as unknown, never as
  `"false"`. It is read at delivery from this project's
  own records, so a story in another project attached to the same item is not
  seen. It does not guarantee anything once read: an attachment or transition
  after the read is not reflected. What to do with it is the connector's
  decision;
- `actor`: who caused it;
- `credential`: whose account the connector acts with.

**Actor and credential are separate.**

- `actor` is a Hashd user (`kind: user` with `user_id`), `kind: system`, or `kind: unknown` when nobody can
  be named. It is never a guess. A user is the authenticated Hashd account that
  requested the action. It is not an independently verified person: a client
  that sends one shared account's token is reported as that account.
- A workstream reaching ready to merge is caused by the system, and acted on
  with the story owner's account (`credential.kind: owner`).
- A pull request's changes request (`workstream_changes_requested`) is made by
  the reviewer; the event is caused by the system, which observes that request
  and announces it, and is acted on with the story owner's account
  (`credential.kind: owner`) for a personal connector, as for ready to merge.
- A workstream starting implementation (`workstream_started`) is caused by the
  system, and acted on with the story owner's account
  (`credential.kind: owner`), as for ready to merge.
- A merge or a PR link that Hashd performed (`hashd merge`, `hashd pr create`)
  is caused by the account that requested it. It is acted on with the
  story owner's account, as for ready to merge.
- A story milestone is caused by the signed-in account, and acted on with
  that account. That includes an operator marking a story implemented,
  abandoning it, or closing it with a reference.
- A story Hashd found implemented, once every workstream finished, and a
  story Hashd's merge archive closed by person because a person merged its PR
  on the forge, are attributed to the **story's owner** (`kind: user` with the
  owner's id) and acted on with the owner's account (`credential.kind:
  owner`). This records who is responsible for the story. It does not claim
  the owner performed any merge; each merge keeps its own attribution above.
  An unassigned story's event has an
  `unknown` actor, and a personal connector is refused it: there is no account
  to act with.
- `unknown` covers:
  - a request with no authenticated account, including solo-mode loopback
    requests;
  - a cancelled run (`run_stopped`), whose record does not say who cancelled it;
  - a merge or PR link from an execution started before the requester was
    recorded;
  - a merge Hashd only found done: a PR merged on the forge by somebody
    else, or a merge finished by hand after conflicts. This holds even when
    a `hashd merge` was waiting for it.

**Credentials.** `credential` names the account Hashd supplied to the
connector host for this delivery. It is the same account a note would use: the
author's or work owner's own connected account for the attachment's
destination, and never a fallback account, in solo and team mode alike. For a
`"project"` connector it is the project's account, in both modes
(`credential.kind: project`, with no `user_id`).

`credential` is not a guarantee of the remote identity a handler acts with.
Hashd hands the account only to the connector's own credential loading, so a
handler must build its client through that credential-aware loader, the same
way its write backend does. A handler that reads another token, file or
environment variable acts as whoever that belongs to, and Hashd cannot see or
prevent it.

**Delivery.**

- Checked with the same gates as outbound notes: a connector that is
  configured, declares that it modifies external systems, and still points at
  the attachment's destination.
- Each occurrence starts once and is delivered once to each subscribed
  attachment. It is never retried.
- Events are unordered: two facts about one story can arrive in either
  order, so a handler that changes state should be safe to apply in either
  order.
- A delivery that fails is written to the server's log and not to the story:
  "not sent" when it was refused before the connector was reached, and
  "not confirmed" when the connector may have acted.
- Hashd does not record what a connector did with an event.

### Stored-item change values (opt-in)

When a story is planned, Hashd stores a copy of each outside item it
references, with the item's change value at that time: the per-item value the
connector writes as `version` on the `ResourceReference` it returns (Jira's
`updated`, a Confluence page's version number). A connector that can read
that value again declares `READ_VERSIONS`, and Hashd can then check whether a
stored copy is still current and still visible to the person whose story
depends on it.

`READ_VERSIONS(project_dir, items)` receives a list of `StoredItem`, one per
stored copy:

| Field                 | What                                                    |
| --------------------- | ------------------------------------------------------- |
| `connection_id`       | where the item lives, as its capture recorded it (a site, a workspace, a Figma file key) |
| `resource_id`         | the item's id there, as stored                          |
| `canonical_reference` | the item's `@connector:argument`, as stored             |
| `version`             | the change value recorded with the stored copy          |

It returns a dict from each item's identity, `item.key` (the pair
`(connection_id, resource_id)`), to an `ItemVersion`. Answers are never keyed
by `canonical_reference`: two stored items can share a spelling (`frontend#7`
and `backend#7`, a "Login" frame in two Figma files, one key on two Jira
sites), and each gets its own answer. On the wire the host returns each answer
with that identity, and core matches it to the stored item by connector,
`connection_id` and `resource_id`. An `ItemVersion` is exactly one of:

| `outcome`        | Meaning                                                              |
| ---------------- | -------------------------------------------------------------------- |
| `value`          | `value` is the item's current change value, in the form `version` is recorded; an optional `reason` is the connector's note on what the value covers, shown beside a change (Figma's says the file changed, not the frame) |
| `no_access`      | the tracker refused the item to the reading account                  |
| `not_checked`    | the item could not be checked; `reason` says why                     |
| `not_comparable` | the recorded `version` is not a value the item can report, so nothing can be compared |

Beside any outcome, a tracker connector sets `state`: the item's current
state as the tracker names it ("Done", "closed"), whenever it read the item
and the reply named one, from the same request. It never changes the outcome,
and the check below compares nothing on it.

It reads live, with the account the host was handed, and neither reads nor
writes a cache. It is checked with the gates of every read made with an
account: the destination that account was chosen for is required and must
still be where the connector points, by the connector's own
`ACCOUNT_DESTINATION` rule. Each item reaches the connector with its stored
identity unchanged: a `connection_id` is the item's identity, not an account
destination (a Figma reference's is its file key, while its account is for
figma.com). Exactly one answer comes back for every item asked about. An item the
connector omits, an empty `value`, and every item of a call that raises are
not checked, with the reason; an answer for an item that was not asked is
dropped.

**How core reads an answer.** Core compares strings and nothing else. It
parses no date and names no connector:

- a `value` equal to the recorded `version` means unchanged;
- a different non-empty `value` means changed;
- `no_access` means the reading account has no access to the item;
- `not_comparable` (a Figma capture made before change values were recorded
  holds Hashd's own sync time) is skipped: no check and no notice. It is
  never could not be checked;
- everything else is could not be checked.

The check is advisory. Whatever it finds, the story keeps reading the stored
copy. A connector that declares no `READ_VERSIONS`, is not installed, or has a
refused declaration gets no check, and no notice, also when the read itself
finds it so: the host refuses such a read with the diagnostic source
`connector_host.versions_excluded` (`connectors.VersionsExcludedSource`),
which core reports as nothing, as it does an `account_destinations` answer
marked `excluded` (the connector is not installed or its declaration is
refused).

## 2. @connector:ref Resolution

### How it works

The Go tokenizer `refs/refparse` is canonical. Each connector declares
`REFERENCE_PATTERN`, an RE2 argument grammar exposed as `reference_pattern`
beside `has_reference_action` in the existing capabilities declaration. For
example, Jira declares issue-key/number syntax; an arbitrary `@word` is not a
connector reference. Built-ins declare their patterns in `BuiltinTypes`.

Matching begins at a word boundary. Emails, git URLs, credential URLs, package
scopes, mentions, and at-signs inside paths are plain text. `\@jira:PROJ-123`
and anything in a Markdown code span/block are also literal. `@file:./src/foo.go`
accepts repository paths and leaves sentence punctuation and Markdown closers
outside the reference.

Planning captures connector sources under the story's content owner. Chat
resolves newly submitted operator-authored text through the same tokenizer. Cold
chat replay keeps each historical user turn as written, with a notice in that
turn naming any earlier reference source that cannot be read now and its actual
Diagnostic. Historical references never refuse a rebuild; no per-turn source
snapshot is inferred. Implementation
receives linked source files separately and leaves all authored text unchanged.

### Reference types

| Pattern                 | What happens                                         |
| ----------------------- | ---------------------------------------------------- |
| `@figma:job-list`       | Resolves to cached file references (JSON, SVG, TXT)  |
| `@github:owner/repo#42` | Resolves to cached/fetched GitHub issue details; `@github:42` is shorthand for the configured repository |
| `@jira:PROJ-123`        | Resolves to cached/fetched Jira issue details        |
| `@jira:123`             | Resolves using default project key from config       |
| `@jira:OTHER:456`       | Resolves to `OTHER-456` (cross-project)              |
| `@diff`, `@story`, etc. | Built-in refs -- not routed to connectors            |

### ARTIFACT_RESOLVER contract

Batch interface -- receives all refs for the connector at once:

```python
def resolver(project_dir: Path, refs: list[str], fetch: bool) -> dict[str, ResolvedArtifact]:
```

- `fetch=True`: check staleness, fetch on cache miss (interactive contexts)
- `fetch=False`: cache only, error if missing (batch stages)
- Returns `ResolvedArtifact` with file references (path, format, size, description) or error
- Failures carry the existing `Diagnostic` in `ResolvedArtifact.diagnostic`; `error` may also retain source text. Author the reason and repair advice where the provider error is still available. Core never classifies provider prose.
- A tracker connector may also return `projection`, an `ItemProjection`: the
  item's type, state, revision, tags, display-only `attributes` in the
  tracker's own words, parent and child `links`, and `fields`, each a
  `ProjectedField` holding one field converted to Markdown (whole, with the
  SHA-256 of its bytes) under a role: `description`, `acceptance_criteria`,
  `repro_steps` or `other`. The connector maps its own facts into the neutral
  hints `story_type_hint` (`feature` or `bug`) and `target_repo_hint`. The
  contract names no tracker's concepts. Convert HTML with
  `hashd_client.html_markdown.html_to_markdown`, so every connector projects
  the same HTML to the same bytes; also write the Markdown as an `md` file in
  `files`, which is what the planner reads.

### Resolution output

Specific refs get file metadata:

```
@figma:job-list resolved to:
  Source: Figma: Job List (375x812pt)
  Figma source JSON: .cache/figma/frames/job-list.json (48KB)
  SVG visual export: .cache/figma/frames/job-list.svg (14KB)
  Structural text summary: .cache/figma/frames/job-list.txt (2KB)
```

### Error handling

An unresolved reference refuses the work before the agent starts. All failures
are listed together, each with its provider's reason and repair advice and a
backslash escape. A string-only error is preserved without an invented cause or
fix. The story's existing retry/edit commands remain available. A provider's
“missing or inaccessible” response is never restated as proof of nonexistence.

If this story already holds a verified stored copy, a failed refresh uses that
copy with a notice stating why it could not be refreshed. Another story's or
person's cache is not a fallback. Per-artifact Diagnostics survive the existing
connector-host conversion intact, including their explanation, help and evidence.

### Deduplication

Same ref appearing multiple times: first occurrence gets full metadata, subsequent get `(see @connector:ref above)`.

### Substitution safety

Substitution uses tokenizer byte spans for successful newly submitted chat references only.
Failures are refused, never replaced by inline error text. Grammar matching and
`BoundaryTail` keep adjacent identity text from matching a shorter reference.

---

## 3. Connector-Provided Tools

### ToolSpec

```python
@dataclass(frozen=True)
class ToolSpec:
    name: str                  # globally unique, model-facing
    description: str           # one line, shown to the agent
    parameters: dict[str, str] # param_name -> description; each an optional string
    handler: Callable[[ToolContext, dict[str, str]], str]
    read_only: bool = False    # the tool only reads; see "Where tools run"

@dataclass(frozen=True)
class ToolContext:
    settings: dict[str, str]   # the connector's effective settings (declared fields, never secrets)
    account: dict[str, str]    # the work owner's stored account; empty for a sign-in method with no fields
    destination: str           # where that account is for
    cache_dir: Path            # the connector's own cache
    project_dir: Path          # the project directory the host read this call's configuration from
```

A handler uses only its context. It reads project configuration only through
its connector's own providers (`ARTIFACT_RESOLVER`, `SEARCH_REFERENCES`) given
`project_dir`, which under a work-owner call is the server's pinned snapshot
the host checked the call's destination against. It reads no other project
file, environment variable or login. Core and the connector host speak tool contract
version `TOOL_CONTRACT_VERSION` (1); a call at any other version is refused,
with no compatibility path.

### Where tools run

Tools run on the server, in its connector host. An agent reaches them, wherever
it runs, through hashd's connector tool server (`hashd-tools`, `hashd code
connector-tools-mcp`), which forwards with the run's token:

- `GET /connector-tools?project=<p>` lists the tools the project's configured
  connectors declare.
- `POST /connector-tools/call?project=<p>` with `{connector, tool, arguments}`
  runs one. Only a declared tool, and only its declared parameters, are
  accepted. Each call runs with a cache private to that call under the
  project's `.private-reads/`, with either the work owner's account or the
  project's: nothing it fetches is read from or left in a cache other users
  share, and the cache is removed when the call returns.

A tool that does not declare `read_only=True` is not read-only. A read-only
run (a stage whose invocation shape is `writes: false`) lists and calls only
read-only tools: the listing leaves every other tool out, and a call to any
other tool is refused with 403 before the tool runs. Write runs and user
requests list and call every tool.

The tool server holds no connector package and no connector credential, so a
runner carries neither.

### Error handling

Tool failures injected as result text (not raised). Model is instructed to stop if the error is critical. Errors surfaced to human at next opportunity. Results truncated at 100KB.

---

## 4. Per-Project Artifact Cache

Each connector gets a cache directory:

```
projects/hbc/.cache/<connector_name>/
```

The connector owns its cache layout. Core doesn't read it directly -- the `ARTIFACT_RESOLVER` manages the cache.

### Cache lifecycle

- **Populate**: `hashd <connector> import` or fetch-on-miss
- **Refresh**: `hashd <connector> sync` or staleness check (profile-dependent)
- **Read**: `ARTIFACT_RESOLVER` reads from cache, returns file references
- **Inspect**: files are plain text/JSON/SVG, human-readable

### Cache strategy

Connectors declare `CACHE_STRATEGY` to control workstream behavior:

- `"live"` (default): always reads from the shared project cache. Used by GitHub and Jira (cheap API calls, data changes frequently).
- `"snapshot"`: cache is frozen into the workstream ops dir at provisioning time. Implementation reads from the snapshot, zero API calls. Used by Figma on conservative/standard profiles (6 API calls/month on free tier).
- Callable `(project_dir) -> str`: dynamic strategy. Figma uses this to go live on aggressive (enterprise) profiles.

Snapshot is copied by `snapshot_connector_caches()` during `provision_workstream()`. The resolver reads from the workstream snapshot via `contextvars` without changing the `ARTIFACT_RESOLVER` interface.

---

## 5. Connector Tool Server

`server/internal/cli/connector_tools_mcp.go` -- the stdio MCP server
(`hashd-tools`) through which an agent calls connector tools.

### How it works

1. Orchestrator writes MCP config before agent invocation (format varies per agent)
2. Agent starts `hashd code connector-tools-mcp --project <p>` as a stdio subprocess
3. On `tools/list` it lists the project's tools from the server (`GET /connector-tools`)
4. On `tools/call` it forwards the call (`POST /connector-tools/call`) and returns the result, or the server's refusal as an error result

### Supported agents

| Agent       | Config mechanism                                          |
| ----------- | --------------------------------------------------------- |
| Claude Code | `--mcp-config` flag with JSON file                        |
| Codex       | `.codex/config.toml` in worktree                          |
| OpenCode    | `OPENCODE_CONFIG_CONTENT` environment overlay (`mcp` key) |
| Kimi Code   | `--mcp-config-file` flag with JSON file                   |
| Qwen Code   | ACP `session/new` / `session/resume` payload              |

### Tools run as the work's owner

A connector's tools act for the person who owns the work, in every mode: the
owner the run's token recorded when the stage started (the workstream's, or the
story's when there is no workstream), so a reassignment takes effect at the
next stage.

- The server runs the tool in a connector host handed only that person's stored account for the connector's
  destination, and pinned to it: the host refuses before the tool runs if the
  connector points elsewhere. A credential value in what the tool returns is
  replaced with `[REDACTED]`.
- With no usable account (none stored, a run that names no owner, a declaration the
  host refused) the tool does not run, and the call is refused naming the
  sign-in command. Project configuration and environment credentials are never
  read instead. The stage itself is never refused for it.
- The agent never sees a connector credential: the account stays on the server.

---

## 6. Shipped Connectors

### Outbound story notes

hashd posts a story note on a tracker **only with the connected account of the
person the note speaks for**, in solo mode as in team mode. That is the
signed-in user whose action caused it (an approval, an edit, an answer), or
the linked story's owner for a workstream milestone (ready to merge, merged, PR
link), whoever clicked, and for a gate-age crossing, which is withheld and
recorded for a story with no owner; any other note with no recorded author on a
solo server is the installation person's own. Tracker story creation and connector events follow
the same rule for the same destination, with no fallback account for an event.
Commits, pushes and PRs are unchanged.

- **GitHub issues, Jira, Azure Boards, ClickUp, and every other connector that
  takes your own account:** each user can connect their account for one
  destination on the connector's Web page, or with
  `hashd connector login <connector> --destination <site, Workspace ID or
organization> [--method NAME] [--field KEY=VALUE]...`, and check or remove it
  with `hashd connector status` / `logout`. `--method` picks one of the
  connector's sign-in methods (asked on a terminal when it has several);
  fields that are not secret go in `--field` or are asked; the secret is read
  hidden or from stdin. It is stored encrypted and never shown again. A note on an item at that destination
  is posted with that account. The server hands it only to the connector for
  that one write. With no account connected for
  the destination, the note is withheld unless the project chose a fallback
  account (below).
- **GitHub issues** signs in for a host (`github.com`, or an Enterprise host)
  and the account covers every repository there. Two ways: an **Issues token**
  (a fine-grained token with Issues: Read and write, the safer choice, since it
  can do nothing else), or **Use my forge login**, offered only once you have
  stored one for that host (`hashd forge login`, Settings > Forge). The forge
  login is not copied: the account reads it when it is used, so rotating it
  carries through and removing it leaves the account unusable rather than
  falling back to anything else. It can do far more than issues need.

  ```
  hashd connector login github --destination github.com --method "Issues token"
  hashd connector login github --destination github.com --method "Use my forge login"
  ```

**GitHub issues has an account of its own**, like the other trackers: until
you sign in to it (with an Issues token or, by choice, your forge login),
GitHub reads are refused, notes are withheld and
`hashd connector github check` is refused, in solo mode as in team. Its
fallback accounts (below) use `destinations` (hosts or repository URLs, each
standing for its host), so one approves every repository on a host.

**Withheld notes.** A note is withheld until its author has an account
connected for that destination, and when nobody is identified and nobody
stands in, as only team mode allows: a request with no signed-in user,
an unassigned workstream, or a note queued before an upgrade. A withheld note is recorded on the story as
**not sent**, with the reason. The action that caused it still succeeds.

**Failed and unconfirmed notes.** Every note that is not confirmed --
withheld before any write (**not sent**), rejected by the connector, or left
without an outcome after an attempt (**not confirmed**) -- is recorded on the
story in a grouped `story_note` failure with the complete note body, target
attachment (`connector`, `connection_id`, `resource_id`), milestone `kind`,
applicable `link`, recorded author (`author_user_id`, `author_role`) when
present, and any failure diagnostic (never credentials). Hashd does not retry
unconfirmed notes automatically; check any not-confirmed item on its tracker
because the note may already be present there, or ask for a retry, which
checks first (below). `GET /stories/{id}` exposes
every still-outstanding note across all grouped failures (including previously
recorded rows) in `outstanding_notes` with a stable `<event_id>:<note_index>`
identity, destination, complete body, reason and `unconfirmed` flag, gated by
`available_actions` entry `dismiss_story_notes`. Operators can clear selected
notes in hashd without posting to any tracker using `hashd story note dismiss
<story> [--item <ref>]` (or `POST /stories/{id}/notes/dismiss` with mutually
exclusive `note_id` or `item`, or neither to dismiss all); unmatched selectors
are refused without widening, and original history, sibling notes, unrelated
failures and later occurrences are preserved. Web and TUI (`hashd watch`) story
detail each render every outstanding note under Tracker notes with its
destination, complete text, failure reason, unconfirmed-delivery warning (check
the tracker because the note may already be present), a verbatim Copy control,
and a `dismiss_story_notes`-gated Dismiss control submitting only that note's
identity (reached in the TUI with `Tab`/`Shift+Tab` and `Enter` or click, with
no new keybinding).

**Read-only note verification (`sync_check`).** Because an unconfirmed tracker
write may still have landed, core can verify read-only whether an original
story note is already on its attached item before permitting another write.

- **Account and payload selection.** `Server.CheckStoryNote` reuses
  `StoryNoteHost`'s account selection and fallback attribution and
  `SendStoryNote`'s operation selection (`comment` vs `link_pr`) for the
  original connector, connection ID, resource ID, note body or PR URL and
  account context. It never writes, regenerates the note from current story
  content, switches accounts to obtain evidence, or alters ordinary delivery,
  events or Slack posts.
- **Host verb and wire contract.** The connector host's `sync_check` verb
  reuses `HostRequest.write` (`SyncWrite`) and `expected_scope`, enforces the
  same `SYNC_BACKEND` gates and destination match against `REMOTE_SCOPE` under
  one `pinned_project_yaml` snapshot as `sync_apply`, and keeps execution
  strictly separate from `_apply_write`. `HostResponse.check_result`
  (`SyncCheckResult`) reports `op`, `external_id`, `outcome` (`present`,
  `absent` or `inconclusive`), `reason` and an optional `diagnostic`. Only
  `absent` (`PermitsWrite()`) establishes confirmed absence and permits a
  subsequent write; any refusal, missing/unrecognized result, or failed read
  remains `inconclusive` with its underlying reason.
- **Person-initiated retry.** `hashd story note retry <story> [--item <ref>]`
  (all outstanding notes without `--item`; `--item` forwarded unchanged for
  server-side matching, an explicitly empty one refused rather than widened)
  calls `POST /stories/{id}/notes/retry` (gated by `retry_story_notes`;
  `note_id`, `item` or neither, as dismiss) and reports only that the retry was
  accepted; `hashd show <story>` reports the outcome. The Web story Overview
  offers a `retry_story_notes`-gated Retry control beside Copy and Dismiss on
  each outstanding note, independent of Dismiss; it submits only that note's
  `note_id`, never its item, so a sibling note on the same item is untouched.
  An accepted dispatch shows the server's acceptance message (not a delivery
  claim) and reloads the page, where the note stays listed until the retry's
  recorded outcome resolves it and Retry is withheld while the retry runs; a
  refusal renders its full Diagnostic under the notes. TUI (`hashd watch`)
  Story Detail and the Arc proposal workspace offer the same per-note Retry
  button between Copy and Dismiss, shown only when `retry_story_notes` is
  available (and, in the workspace, while it is connected and its read
  confirmed), reached with the existing `Tab`/`Shift+Tab` and `Enter` or click
  with no new keybinding; it sends only that note's `note_id`, shows the
  acceptance message or the refusal's full Diagnostic as a toast, and keeps the
  note listed until a later story read no longer serves it. Unlike Dismiss, which
  clears notes in hashd without any tracker write, Retry posts a note when its
  check confirms absence. The route dispatches
  `StoryNotesWorkflow` as `storynote-retry:{project}:{number}` with each
  selected note's original recorded text, kind, connector, connection, item,
  link and author. Per note, `DeliverStoryNote` revalidates the identity as
  still outstanding, chooses one host with `StoryNoteHost` (the original
  author's account and fallback attribution), checks with `CheckStoryNote`,
  and only when `PermitsWrite()` sends the checked note through `SendStoryNote`
  on that same host, so the destination and wording checked are the ones
  written. `present` resolves the note without writing; `inconclusive`, a
  refused or failed write and a lost activity outcome keep it outstanding
  under its original identity (`retry_of`) with the current reason. One
  `story_note` `operation_result` (`resolution: retried`) records the settled
  identities in `resolved_notes` and every unresolved one; ordinary milestone
  delivery is unchanged and never checks first. The connector contract is
  unchanged: the retry uses the existing `sync_check` and `sync_apply` verbs.
- **Backend contract.** A connector's `SYNC_BACKEND` opts in by implementing
  optional read-only methods returning `hashd_client.connectors.SyncCheckResult`:
  `check_comment(external_id, text)` and `check_link_pr(external_id, pr_url)`.
  A backend that omits a method answers `inconclusive`.
- **GitHub issues.** `NoteBackend` reads fresh paginated comments from the
  configured host-qualified repository (`repository_scope` and
  `iter_comment_pages`) without touching the artifact cache, matching the
  complete original comment body (normalizing line endings only, preserving
  hashd's marker and any attribution) or hashd's `Linked PR: <url>` comment.
  Unreadable comment bodies, incomplete pages, timeouts and API refusals remain
  `inconclusive` and never establish absence.
- **ClickUp tasks.** `NoteBackend` reuses `_get_item`'s task and Workspace
  verification and `_read_comments` pagination and compares the structured
  `comment` blocks directly, so a lossy `comment_text` projection can neither
  hide a match nor invent one; `Linked PR: <url>` matches through split
  auto-linked blocks. Richer blocks are readable non-matches; missing or
  malformed blocks and failed pages remain `inconclusive`.
- **Jira issues.** `JiraOutboundNotes` shares `iter_comment_pages` and the
  numeric issue-id rule, comparing Server/DC text and Cloud ADF against the
  representation `add_comment` sends, preserving `PR linked: <url>`.
  Documents richer than a plain note are non-matches; unreadable bodies,
  incomplete pages and API refusals remain `inconclusive`.
- **Linear issues.** `NoteBackend` reuses `get_item`'s workspace and issue
  identity checks and its comment and attachment pagination, never the
  artifact cache: a comment matches its complete Markdown body (preserving
  hashd's marker), and a pull-request link matches the native attachment
  `link_pr` records -- `Pull request` and the same URL -- never a URL in a
  comment or a differently titled attachment. Failed or undecodable reads
  remain `inconclusive`.
- **Azure Boards work items.** `AzureNotes` reuses `_attached_item`'s
  organization and work-item identity checks and `_read_comments`'
  continuation-token pagination: a comment matches the Markdown Azure
  recorded -- the representation `add_comment` posts, so an html comment is
  not it even when it renders the same -- and a pull-request link matches the
  relation `link_pr` writes, the artifact for an Azure Repos pull request in
  the organization (whose code read the check needs too) and a hyperlink for
  any other URL, together with its `Linked PR: <url>` comment. Either half
  alone is explained partial delivery; failed, refused and undecodable reads
  remain `inconclusive`.

**Fallback accounts are temporarily suspended.** A project's choice of a
fallback account, described below, is currently never honoured, for GitHub,
Jira, Azure Boards and ClickUp alike. Each such note is recorded on the story as
**not sent**, with the reason "Fallback accounts temporarily suspended". A
person's own connected account is used exactly as before, and solo notes follow
the same account rule as team -- the author's or work owner's own account for
the attachment's destination -- with this fallback policy unchanged for notes
and no fallback for events. The central definitions and the project choices are kept as they
are, and no configuration change is needed. They take effect again when
fallback accounts are restored. The rest of this section describes how they
work then.

**Fallback accounts (optional, off by default).** A team project can choose
an approved account to post a connector's notes for a person who has **not
connected** an account of their own for the destination, under that
connector's own section (`github`, `jira`, `azure`, `clickup`).

**Defining an account (server administrators).** Only a server administrator
defines fallback accounts, in the central config. This is the file
`hashd config set` writes, and it needs an owner or admin in team mode.

- `destinations`: where the account may post, as the connector names its
  account destinations -- sites, organizations, Workspace IDs, or GitHub hosts
  (a repository URL stands for its host).
- The credential is one complete set of the connector's own sign-in fields. A
  field that only identifies the account (Jira's `email`) is written as a
  value. Every secret is written only as `<field>_env`, naming the server's
  environment variable that holds it: `token_env`, `api_token_env`, `pat_env`
  or `access_token_env`. A secret written as a value is refused, and neither
  file ever holds one.

```yaml
jira:
  outbound_notes:
    fallback_accounts:
      hashd-automation:
        label: Hashd automation # the name the note gives for who posted it
        destinations: [https://example.atlassian.net]
        email: hashd-bot@example.com
        api_token_env: HASHD_NOTES_JIRA_TOKEN # or pat_env, for Server/DC
github:
  outbound_notes:
    fallback_accounts:
      hashd-automation:
        label: Hashd automation
        destinations: [github.com]
        token_env: HASHD_NOTES_GITHUB_TOKEN
```

**Choosing one (a project).** A project opts in by name in its own config, for
example `jira.outbound_notes.fallback: hashd-automation`. A project cannot
define an account itself, name a different environment variable, or send an
account's credential anywhere else.

The rules:

- The person's own connected account is always used first.
- The fallback posts only when that person has no account for the destination,
  and only to a listed destination.
- It is never used when the person's account cannot be read (a chosen forge
  login that is gone included) or the tracker rejects it, when nobody is
  identified, when the choice or definition is incomplete, or when the
  variable is unset. Each of these records the note as not sent, or not
  confirmed, with the reason.
- The note ends with "Posted by <label> on behalf of <person>, who has not
  connected their own account to Hashd". Where the connector's comments render
  Markdown (its `NOTES_MARKDOWN`: GitHub, Azure Boards) the name is escaped as
  Markdown; elsewhere it is printed plain, and characters Jira's wiki markup
  would act on are left out. Ordinary punctuation is kept.

### The built-in MCP servers integration

`mcp` is the one connector hashd itself declares, shown as **MCP servers**: no
package provides it, it has no project settings, and it takes each person's
own account -- one per MCP server, stored for the server's literal absolute
https URL (no user information, no query string, no fragment, no `$NAME` or
`${NAME}` reference; the host is normalized to lower case). It rides in the same
personal sign-in flow as every connector:

```
hashd connector login mcp --destination https://mcp.example.com/mcp
hashd connector login mcp --destination https://mcp.example.com/mcp \
    --method "Custom header" --field header_name=X-Api-Key
hashd connector status
hashd connector logout mcp --destination https://mcp.example.com/mcp
```

Two sign-in methods:

- **Bearer token** -- one secret, sent as `Authorization: Bearer <token>`.
- **Custom header** -- a header name you choose (`--field
  header_name=...`, not secret) and its value (the secret, read hidden or
  from stdin).

The header name must be a valid HTTP header name, and must not name -- in any
letter case -- a header hashd or the MCP protocol sets itself: `Host`,
`Content-Length`, `Content-Type`, `Transfer-Encoding`, `Connection`,
`Keep-Alive`, `Proxy-Connection`, `TE`, `Trailer`, `Upgrade`,
`Mcp-Session-Id` or `Mcp-Protocol-Version`. A refused name is refused at
sign-in with the reason naming it, and nothing is stored.

Because hashd declares this integration and no package does, no request for
`mcp` reaches the connector host: its declaration and its destination rule
are the server's own, and `hashd connector status` reports account status
only. A package that reports a connector named `mcp` is refused like any
unusable declaration, and offers no sign-in.

When a stage launches against a repository whose pinned `.mcp.json` declares an
HTTP server with `"auth": "owner"` (see
[Owner-authenticated repository MCP servers](AGENT_MANAGEMENT.md#owner-authenticated-repository-mcp-servers-auth-owner)),
hashd looks up the stage's work owner's personal `mcp` account for that exact
pinned URL and opens a per-attempt loopback proxy on the launch host so the
agent never sees the stored credential. If the work owner has no usable account
for that URL, hashd makes no anonymous attempt: that server is omitted from the
launch while the stage and its other servers continue, the omission is recorded
in `mcp_delivery`, and hashd raises the omission as a notice to the work owner
with the `hashd connector login mcp --destination <url>` command to sign in.
Replacing or removing an `mcp` account takes effect at the next stage launch;
an attempt already in flight keeps the credential opened when it started until
that attempt ends.

The connector overview (`GET /connectors/overview`, the connectors page) lists
each auth: owner server the project's repositories declare, with your own
account status for its URL, so you can see what to sign in to without digging
the URL out of the repository yourself. It reads each repository's `.mcp.json`
at the base-branch commit the server's clone already holds, without fetching;
refused definitions and unreadable repositories are reported as Diagnostics
beside the list. Nothing is read when `mcp.project_servers` is off. On the Web
connector page you choose a listed server and sign in, replace or remove its
account without typing the URL; the TUI's project Settings lists the repository
auth: owner MCP servers and signs in to a selected server's URL; the CLI's
`--destination` form is unchanged.

### GitHub

GitHub issue reference resolver. Use `@github:owner/repo#42` (or `@github:42`, shorthand for the configured repository) in stories, acceptance
criteria, or chat to embed issue context. The connector reads issue details on
demand and caches them; it does not run a sync daemon. `hashd story link
STORY-x` with no reference finds or creates the story's issue: it looks in
`github.repo` for issues, open or closed (pull requests excluded), labelled
`hashd:<project>:<STORY-x>`. One is linked; two or more are refused, each
named. Otherwise the label is created if it is missing, and one issue is
created with the story's title, a body holding the problem, the acceptance
criteria and the "Created by hashd" line (a link to the story unless
`github.link_back` is `"false"` or hashd's `web.public_url` is localhost),
and the stamp label, then linked as `@github:<owner>/<repo>#<n>`. Its remote writes are that
created issue and its label, hashd's outbound story notes -- a comment or a
pull-request link on an issue already attached to a story -- and, only for the
lifecycle events a project subscribes it to, an optional mapped label on that
issue (connector events, above), and default closing on the story's own
`story_implemented` (completed) and `story_abandoned` (not planned) events,
and opt-in closing (completed) on `story_closed_by_person`, never while
another story in this project still in progress shares the issue. An explicit
`github.lifecycle.close` list overrides the defaults, including `[]` to
disable closing, and only a list naming `story_closed_by_person` closes on it.
A subscribed `story_implemented` or `story_abandoned` with a label and no
close list now also closes; `close: []` preserves label-only behavior. A
`story_closed_by_person` label with no close list does not close. There are no
default labels, and unmapped non-terminal events succeed without edits. All but
the created issue and its label are refused unless the configured repository
is still the one the issue was attached from.
It never reopens an issue or removes a label.

See [packages/hashd-connector-github/src/hashd_connector_github/README.md](packages/hashd-connector-github/src/hashd_connector_github/README.md).

### Figma

Design context integration. Import frames, reference in stories/ACs/chat, browse via tools.

See [packages/hashd-connector-figma/src/hashd_connector_figma/README.md](packages/hashd-connector-figma/src/hashd_connector_figma/README.md).

### Jira

Jira issue reference resolver for Jira Cloud (REST API v3) and Server/Data
Center (REST API v2). Use `@jira:PROJ-123`, `@jira:123`, or
`@jira:OTHER:456` in stories, acceptance criteria, or chat to embed issue
context. The connector reads issue details on demand and caches them; it does
not create hashd stories or run a sync daemon. Besides the issue
`hashd story link` creates (below), its remote writes are hashd's outbound
story notes (a comment or a pull-request link) and, opt-in, a status move for a
subscribed event using category defaults or a `jira.lifecycle` override.
The defaults and ambiguity/no-op rules are listed above; existing unmapped
subscriptions now apply them. Notes and moves act only on an
issue already attached to a story, refused unless `jira.url` is still the site
the issue was attached from. Only the story's own terminal events
(`story_implemented`, `story_abandoned`, `story_closed_by_person`) may move an
issue to a status in Jira's done category, and not while `attachment_shared`
says another unfinished story still uses it; nothing reopens an issue. See
[Lifecycle moves](packages/hashd-connector-jira/src/hashd_connector_jira/README.md#lifecycle-moves).
`hashd story link STORY-xxx PROJ-123` links a story to an existing Jira issue,
and `hashd story link STORY-xxx` finds the issue labelled for it in
`jira.project_key` or creates one of type `jira.issue_type`; see "Tracker
stories" in [WF.md](../WF.md).

See [packages/hashd-connector-jira/src/hashd_connector_jira/README.md](packages/hashd-connector-jira/src/hashd_connector_jira/README.md).

---

### Confluence

Read-only Cloud page artifacts via `@confluence:123456` on the configured site.
Typed full URLs are unsupported by current shared input parsing. Bundled but
unconfigured; set the site with
`hashd connector confluence configure --set url=https://SITE.atlassian.net/wiki`.
Raw JSON/storage and a readable projection retain current content and report
conversion limitations. See the [provider guide](packages/hashd-connector-confluence/src/hashd_connector_confluence/README.md)
for token routes, tenant-verification limits and configuration. No connector CLI.
Each person reads Confluence with their own account for the site
(`hashd connector login confluence --destination https://SITE.atlassian.net`,
or its Web page): their Atlassian email and an API token. Chat references
use it in both modes.
The read-only `confluence_get_page` tool reads one page by id, `@confluence:` form or
page address on the configured site, live, through the same path as a reference
read and writing the same cache files, and answers failures as an `Error:` result.

### Notion

Read-only Notion pages via `@notion:<page address or id>`: a 32-hex page id,
dashed or not, or a page address on `notion.so`, `app.notion.com` or
`<workspace>.notion.site`.
Each person signs in with their own token (`hashd connector login notion`):
an internal connection's token or a personal access token. Every account is
for `notion.so`, with no site setting. A page is read as Notion's Markdown
under a short header; content Notion left out or could not render is listed in
that header, not fetched. Sub-pages and linked pages are not read, and files
are not downloaded. A page Notion does not find may not exist or may not be
shared with the sign-in. See the [provider guide](packages/hashd-connector-notion/src/hashd_connector_notion/README.md).
The read-only `notion_get_page` tool reads one page by address, id or
`@notion:` form, live, through the same path as a reference read and writing
the same cache files, and answers failures as an `Error:` result.

### Azure Boards

Azure DevOps Services work items use `@azure:123` or the shared reference picker.
Search stays within the configured organization/project, or the projects
`azure.intake.sources` names in that organization; native state, assignee and
type filters preserve Azure values, and area path, iteration, tag, team,
`changed_since` and saved-query filters scope the listing to the team's board,
with `azure.intake` setting the picker's defaults. Explicit numeric references can read any
work item accessible to the credential within that organization, including other
projects. The configured project limits search, not direct-ID access; Azure
credential permissions and existing Hashd caller/project authorization still apply.
Full returned JSON reaches preview and
the same owned planning capture as typed references. Related targets and history
are not implicitly fetched, and there are no ownership claims. The `azure_get_item`
tool (Item tools, under Shared tracker helpers) also reads every comment page, lists
every relation by the type Azure reports, and takes
`<organization_url>/<project>/_workitems/edit/<id>` addresses in the configured
organization. The only remote
writes include outbound notes on attached items and state moves on events
subscribed through `azure.events.subscribe`, forward-only across state categories
except for `workstream_changes_requested`. By default,
`requirements_approved` and `workstream_pr_link` target `InProgress`,
`workstream_ready_to_merge` and `workstream_merged` target `Resolved`,
`story_implemented` targets `Completed`, and `story_abandoned` targets `Removed`.
An explicit `azure.lifecycle.<event>` entry replaces only its own event's
default. A category entry (`{category, states}`) retains category and state
validation; an explicit-state entry (`{to: [state names]}`) moves to the first
listed state the item's type has, by exact name, bypassing the same-category
shortcut, the per-event category restriction and the sharing gate below, but
never moving back across categories (`Proposed` < `InProgress` < `Resolved` <
`Completed`, `Removed` reachable from any unfinished category) except for
`workstream_changes_requested`, and never touching a finished item; it is refused
without a category fallback when none is available, and its optional `from` list
restricts it to items currently in one of those states and refuses any other
without a write. Either form is tested
against the revision it was decided on. `workstream_started` and
`workstream_changes_requested` require an explicit entry (`workstream_changes_requested`
is the only event whose move may go back across categories, and its category form
allows `InProgress` only).
`story_closed_by_person` is terminal, may target `Completed` only, and has no
default: unmapped, it succeeds without a write.
A missing category succeeds without a write only for a default; several states
require a choice in `azure.lifecycle.<event>.states` even for a default.
Finished items are never touched by either form. For category moves, only a story's own
terminal events finish an item, and only when `attachment_shared` is `"false"`: `"true"` leaves it alone,
while an absent or unknown fact refuses the terminal move. The fact covers
other stories still in progress in this project.
`hashd story link STORY-xxx 1234` links a story to an existing Azure DevOps
story, `hashd story link STORY-xxx` finds the work item tagged for it in
`azure.project` or creates one of type `azure.work_item_type`, and
`hashd story unlink STORY-xxx` removes the link in hashd only; see "Tracker
stories" in [WF.md](../WF.md).
Set `azure.organization_url` and `azure.project` with
`hashd connector azure configure --set KEY=VALUE`. Each person signs in for the
organization with `hashd connector login azure --destination https://dev.azure.com/ORGANIZATION`,
with **Use my Entra sign-in** (renewed on use), a personal access token or an externally supplied Entra access token; chat
references use it in both modes. See the [provider guide](packages/hashd-connector-azure-devops/src/hashd_connector_azure_devops/README.md).

Azure Boards permission selection follows the operation, including POST reads:

| Boards operation | Required resource-prefixed permission | Retained grant satisfying it |
| --- | --- | --- |
| Item/reference reads; fields, types, states and team settings; saved-query definition/execution; WIQL, batch and search POSTs; story-stamp lookup | `499b84ac-1321-427f-aa17-267ca6975798/vso.work` | `499b84ac-1321-427f-aa17-267ca6975798/vso.work_write` inherits Work read |
| Work-item creation/updates, comments, PR relations and lifecycle state changes | `499b84ac-1321-427f-aa17-267ca6975798/vso.work_write` | Work write directly |
| Azure Repos PR lookup before adding an artifact relation | `499b84ac-1321-427f-aa17-267ca6975798/vso.code` | `499b84ac-1321-427f-aa17-267ca6975798/vso.code_write` inherits Code read |

For renewable access, configure `vso.work_write` and `vso.code` in the app's
Azure DevOps delegated permissions and have a tenant administrator grant consent
when required. Establish your organization binding, then select the Boards method:

```sh
hashd forge login --host dev.azure.com --scope your-organization --device-code
hashd connector login azure --destination https://dev.azure.com/your-organization \
    --method "Use my Entra sign-in"
hashd connector azure status
```

For missing Boards consent, repair the registration or consent as the refusal
instructs, then rerun the connector login command above. It enters the existing
browser/device-code flow requesting the Boards resource, then retries the binding.
Retry the failed operation manually. Web connector settings offers the same method
without fields when your organization has a renewable binding; its recovery
instructions lead to that CLI command. This is a personal account, unavailable
with `--project-account`.

For **Entra access token**, an explicit Bearer `insufficient_scope` refusal names
the operation's permission. Have the supplying app's administrator configure and
consent to it, obtain a replacement token, and store it with:

```sh
hashd connector login azure --destination https://dev.azure.com/your-organization \
    --method "Entra access token"
```

Retry the failed operation manually. `hashd forge login` cannot renew a pasted
token. `hashd connector azure configure` corrects the destination.

To use one pasted Entra access token for Azure DevOps Git and Boards in the same
organization, store it once as your forge login, then choose the forge-login
method for Boards. This also replaces a separate Boards account:

```sh
printf '%s' "$TOKEN" | hashd forge login --host dev.azure.com --scope your-organization
hashd connector login azure --destination https://dev.azure.com/your-organization \
    --method "Use my Entra sign-in"
```

On the Web, store the token under Settings > Forge, then open the Azure DevOps
connector's Your account section. Already signed in to Boards separately, choose
Replace account, select **Use my Entra sign-in** and submit Replace account:
Boards is linked with nothing to paste and no further question. The method is
listed once the organization has a forge token or renewable binding.
In the TUI, highlight the connector's row under Settings > Connectors > Tracker
watches (yours) and press `s`: the same sign-in form offers the server's
methods, and submitting **Use my Entra sign-in** links Boards with nothing to
paste and no further question. The TUI Forge rows stay read-only and show the
token's new uses.

On a Team server with `sso.login.azure_devops` on, a person signed in with their
company account needs neither step for an organization in the company's tenant:
until they store a Boards account of their own, Boards uses that sign-in, shown
as **Company sign-in (`<organization>`)**.

Without a renewable binding for the organization, that method reads your current
forge token on every use; nothing is copied into the Boards account. Renew by
piping the replacement to the same `hashd forge login` command, or saving it
under Settings > Forge: Git and Boards both use it. After
`hashd forge logout --host dev.azure.com --scope your-organization`
Boards needs a sign-in again. Removing
the Boards account, or replacing it with its own token through
`hashd connector login`, Web Replace account or the TUI sign-in form with
**Entra access token**,
leaves the Git token as it is: Boards then uses the new token alone. A renewable binding at
the organization always takes precedence. A PAT, or an access token without
Boards' Work write and Code read permissions, is never handed to this method.

Both account entries say what the token serves, from the current selection.
`hashd forge status`, Web Settings > Forge and the TUI Forge row show, for a
linked token: "This token is used for Azure DevOps Git and Azure Boards in
your-organization. Renewing it updates both services." The Boards entry in
`hashd connector status` and Web Settings > Connectors > Your accounts shows the
same sentence. A separate Boards account is not named on the forge entry, which
then names Git alone; its own entry reads "This account is used for Azure Boards
in your-organization." Once the forge token
is removed or can no longer serve Boards, the Boards entry says so and names the
`hashd forge login` command that signs in again. An Entra sign-in also names its
account; a pasted token names none.

PATs retain their existing Basic
credential and Work Items/Code permission guidance. A plain 403 leaves
project/item authorization and token permissions uncertain; expiry and
connectivity failures keep their own diagnoses. Rejection bodies and challenges
may echo a credential and are not copied into diagnostics.


### ClickUp

ClickUp tasks use native task IDs such as `@clickup:86a4xte6z`, or the shared
reference picker, which browses the configured List with ClickUp's native paging
and exact status, assignee, tag and updated-since filters. ClickUp has no native
task text search; picker text is an exact task ID lookup. Custom Task IDs and
URLs are not accepted. Every read verifies the returned Workspace against
`clickup.workspace_id`; explicit task IDs can name any task that token can read in
that Workspace, including other Lists. Full returned task JSON reaches preview and
the same owned planning capture as typed references. Comments, attachment files
and Docs are not fetched; there are no ownership claims. The `clickup_get_item`
tool (Item tools, under Shared tracker helpers) also reads every comment page and
takes `https://app.clickup.com/t/[<workspace id>/]<task id>` addresses in the
configured Workspace, and `https://app.clickup.com/t/<workspace id>/<custom task id>`
through ClickUp's custom task ID lookup. Its remote writes are
tracker task creation, hashd's outbound story notes (a comment or a pull-request link) and, opt-in, a
status move for a subscribed event. An unmapped `story_implemented` or
`story_abandoned` moves any open/custom task to its List's sole closed/done
status; no terminal status leaves it unchanged and succeeds. Several terminal
statuses refuse before writing: configure `clickup.lifecycle.<list id>.<event>`
with `to` and `from` to choose. A configured List/event move replaces the
default, resolves names ignoring case, and only moves from its named `from`
statuses to `to`. Other unmapped events succeed without a move, including
`story_closed_by_person`, which is terminal but has no default move. Notes and status moves
act only on a task already attached to a story, refused unless
`clickup.workspace_id` is still the Workspace the task was attached from. Only
the story's own terminal events (`story_implemented`, `story_abandoned`,
`story_closed_by_person`) may move a task to a closed or done status, and not
while `attachment_shared` says another unfinished story still uses it; nothing
reopens a task.
`hashd story link STORY-xxx 86a4xte6z` links a story to an existing ClickUp
task, `hashd story link STORY-xxx` finds the task tagged for it in `clickup.list_id`
or creates one in `clickup.list_id`, and `hashd story unlink STORY-xxx` removes
the link in hashd only; see "Tracker stories" in [WF.md](../WF.md).
Set `clickup.workspace_id` and `clickup.list_id` with
`hashd connector clickup configure --set KEY=VALUE`. Each person signs in for the
Workspace with `hashd connector login clickup --destination WORKSPACE_ID`, with a
personal token or an externally supplied OAuth access token; chat
references use it in both modes. See the [provider guide](packages/hashd-connector-clickup/src/hashd_connector_clickup/README.md).

### Linear

Linear issues use their identifier, `@linear:ENG-123`, for an issue in any team
of the configured workspace. Each person signs in with a personal API key (it
begins with `lin_api_`) for the workspace:
`hashd connector login linear --destination WORKSPACE`, where `WORKSPACE` is the
workspace URL key, the `<key>` in linear.app/`<key>`, or that URL. There is no
OAuth sign-in. Set `linear.workspace` (required), `linear.team_key` (for the
picker and story creation) and `linear.link_back` with
`hashd connector linear configure --set KEY=VALUE`. A key belongs to one
workspace that cannot be read from it at sign-in, so every read also asks for
the key's own organization and refuses the answer unless its URL key is
`linear.workspace`. The returned issue JSON (identifier, title, description,
state, team, assignee, labels, URL and `updatedAt`) reaches preview and the
owned planning capture; comments, attachment files and linked documents are not
fetched.
The `linear_get_item` tool (Item tools, under Shared tracker helpers) also reads every page of the issue's sub-issues, relations, comments and attachments, listing each attachment as a `link` with its title and address; what an attachment points at is not fetched. An issue that belongs to a Project opens with the Project's name and short summary, ending `(more: linear_get_project <Project id>)`; the Project's overview is never in the issue's answer.
The read-only `linear_get_project` tool takes a Project's Linear id, or its address in `linear.workspace` (another workspace's is refused), and reads the Project's name, address, short summary and full overview, whole, pinned to `linear.workspace`; a failed read returns `Error: ...` with the help lines `linear_get_item` gives.
`hashd doctor` reports the configuration, that the key signs a person
in, that its organization is the workspace and, with `linear.team_key` set,
that the team exists. Its remote writes are tracker issue creation, hashd's
outbound story notes on an already-attached issue (a note is a Markdown comment and
a pull-request link is a native Linear attachment), and workflow-state moves on
subscribed lifecycle events, each sent only after the issue is
looked up by its stored identifier and passes the workspace and moved-issue checks.
State moves follow ClickUp's rules, with the team's sole `completed` state as the
`story_implemented` default, its sole `canceled` state as the `story_abandoned`
default, and overrides under `linear.lifecycle.<team key>.<event>`, keyed by the
issue's own team.
`hashd story link STORY-xxx ENG-123` links a story to an existing Linear
issue, `hashd story link STORY-xxx` finds the issue stamped for it (a description
line equal to the story's stamp, in any team of the workspace, archived included)
or creates one in `linear.team_key`, and `hashd story unlink STORY-xxx` removes
the link in hashd only; see "Tracker stories" in [WF.md](../WF.md). See the [provider guide](packages/hashd-connector-linear/src/hashd_connector_linear/README.md).

The shared reference picker browses `linear.team_key`'s issues and is
unavailable until it is set; typed `@linear:KEY-123` references still work
without it. Picker text matches issue titles, and the filters are an exact
workflow state name, an assignee (`me` or the person's Linear email) and
updated-since; with no state filter it lists the team's open issues. A picked
issue imports as a story through the shared story-source path, and a watch opens
on the reading account's own open issues in the team (`assignee: me`). Results
page with Linear's own cursor, bound to the search that produced it, and pass the
same workspace check as a typed reference.

### Stored-item change values

What each shipped connector's `READ_VERSIONS` reads to check a stored copy
(section 1, "Stored-item change values"). Each is read live with the reading
account, by the item's stored id in its stored destination; anything not
listed as no access is could not be checked.

| Connector | Value recorded and compared | State | No access |
| --------- | --------------------------- | ----- | --------- |
| Jira      | the issue's `updated`, exactly as Jira returns it, read by the stored issue id in the stored site | the issue's `status.name`, read in the same request | a 403, or a 404 carrying Jira's own error body. A 401, a 404 without Jira's error body (a wrong base path), no answer within the request timeout, a reply naming another issue, or an item stored in a site other than the configured one is could not be checked |
| Azure Boards | the work item's revision `System.Rev`, as a decimal string, read with a fields-limited request by the stored work item id in the stored organization | the work item's `System.State`, read in the same request | a 404 carrying Azure's own work-item error body. A 401, any 403 (including insufficient delegated scope: a 403 does not establish item access), a 404 without Azure's error body, a non-JSON answer such as a sign-in page, a reply naming another work item, or an item stored in an organization other than the configured one is could not be checked |
| ClickUp | the task's `date_updated`, exactly as ClickUp returns it, read by the stored task id, accepted only when the returned task's Workspace is the stored one | the task's status name (`status.status`) | never: ClickUp documents no error code for a task that does not exist or that the account cannot access, so every refusal is could not be checked, with its reason. That includes a 429, an answer rejecting the token ("Token not found"), an answer about the token's Workspace grant ("Team not authorized", which says nothing about the person's access to the task), any answer without ClickUp's error body, a reply naming another task or another Workspace, and a task stored in a Workspace other than the configured one |
| Linear | the issue's `updatedAt`, exactly as Linear returns it, read by the stored identifier (such as `ENG-12`) in a request that also reads the API key's organization, accepted only when that organization is the stored workspace and Linear returns the same identifier | the issue's workflow state name (`state.name`), read in the same request | never: Linear documents no error code for an issue that does not exist or that the key cannot see, so every refusal is could not be checked, with its reason. That includes a rate limit (HTTP 429 or `RATELIMITED`), a rejected key, an unreachable API, an answer that contains the key or is not an issue, a key from another workspace, an issue moved to another identifier (named as `@linear:<new identifier>`), and an issue stored in a workspace other than the configured one |
| Confluence | the page's `version.number`, as a decimal string, read without the page body by the stored page id on the stored site | none | a 403, or a 404 carrying Confluence's own error body (`errors` entries with its `status`, `code` and `title`). A 401, a 404 without Confluence's error body (a wrong path or token route, or another JSON error such as a gateway's), no answer within the request timeout, a reply that is not a page or names another page, a reply whose site evidence (`_links.base`) names another site or is missing from a Cloud ID-routed answer, or a page stored on a site other than the configured one is could not be checked |
| GitHub Issues | the issue's `updated_at`, exactly as GitHub returns it, read with `gh api` on the configured host from the stored reference's own repository (not the configured one) by the stored issue number. Captures made before change values were recorded have an empty `version` and are not checked until the story is captured again | the issue's `state` (`open` or `closed`) | a 404 carrying GitHub's own error body (`message` and `documentation_url`), or a 410 (a deleted issue). A 401, a 403 (GitHub also answers rate limits with 403), a 429, a 404 without GitHub's error body, `gh`'s sign-in-required exit (code 4), no answer within the `gh` timeout, a reply naming another issue or repository (a transferred issue), or an issue stored on a host other than the configured one is could not be checked |
| Figma | the file's `last_touched_at`, exactly as Figma returns it, read with the Tier 3 `GET /v1/files/:key/meta` from the stored frame's own file (its `connection_id`, not the configured `file_id`) on every profile, conservative included. One read per distinct file; every frame in it shares the answer, so a change says the file changed, not the frame. No Tier 1 call is made and the monthly call count is unchanged. Captures made before change values were recorded hold Hashd's own sync time (ending `+00:00`; Figma's value ends `Z`) and are not comparable: no check and no notice, and nothing stored is rewritten | none | a 404 carrying Figma's own error body (its `status` with `err`, or `error: true` with `message`): Figma documents it as the file not found. Every 403 is could not be checked, since Figma documents /meta's 403 as a rejected or expired token (one missing the `file_metadata:read` scope is named so). A 401, a 429, a 404 without Figma's error body (a gateway's JSON included), an unreachable API, no answer within the request timeout, a reply that is not JSON, no `last_touched_at` in the reply, or a reply whose `file.url` names another file is could not be checked, for that file only |

## 7. Future Connectors

### Shortcut

Same connector contract, different API client.

---

## 8. Non-Python Connectors

Discovery is Python-only (Neovim model). A Rust/Go connector works via a thin Python shim that delegates to a binary via subprocess or IPC. If we accumulate enough non-Python connectors, add a standardized wire protocol (msgspec-RPC, JSON over stdin/stdout) so shims become generic.

---

## 9. Building a Connector

Step-by-step guide to building a new connector. Uses a hypothetical "Linear" connector as the example.

### Step 1: Create the directory

```
packages/hashd-connector-linear/src/hashd_connector_linear/
    __init__.py
```

### Step 2: Declare the contract

```python
# packages/hashd-connector-linear/src/hashd_connector_linear/__init__.py

CONNECTOR_NAME = "linear"          # unique -- becomes @linear:ref namespace
CONFIG_SECTION = "linear"          # config.yaml section
CACHE_DIR_NAME = "linear"          # .cache/linear/
ACCOUNT_KIND = "personal"          # each person signs in with their own account
```

With its sign-in methods (`LOGIN_METHODS`, section 1), that's the minimum. hashd discovers it, `hashd doctor` shows it, `@linear` is reserved. Everything else is optional.

### Step 3: Add configuration

```python
# packages/hashd-connector-linear/src/hashd_connector_linear/config.py

import msgspec
from hashd_client.connector_env import resolve_connector_env
from orchestrator.lib.project_loader import load_project_yaml

CREDENTIAL_MODES = (frozenset({"api_key"}),)  # the fields of each LOGIN_METHODS entry

class LinearConfig(msgspec.Struct):
    api_key: str = ""  # from the account the server hands the host (section 1)
    team_id: str = ""

def load_linear_config(project_dir):
    raw = load_project_yaml(project_dir)
    section = raw.get("linear", {})
    credentials, _ = resolve_connector_env("linear", {}, section, CREDENTIAL_MODES)
    return msgspec.convert({**section, **credentials}, LinearConfig)

def is_configured(project_dir):
    try:
        config = load_linear_config(project_dir)
        return bool(config.api_key and config.team_id)
    except Exception:
        return False
```

Wire it up:

```python
# __init__.py (add)
from hashd_connector_linear.config import is_configured
IS_CONFIGURED = is_configured
```

### Shared tracker helpers

Mechanics every tracker connector needs live once in `hashd_client.connector_tracker`; use them rather than copying a neighbour's.

- **Reference-search cursor.** A connector with paged reference search hashes its search into a binding and issues `encode_cursor(binding, *positions)` as `next_cursor`. On the next call, `decode_cursor(cursor, binding, message)` returns the stored positions (`[]` for no cursor) and refuses with `ValueError(message)` a cursor that does not decode or belongs to another search. The connector then checks its own positions, their type and range, and refuses a bad one with the same message.
- **Evidence cache.** For connectors that keep a `current.json` manifest plus content-addressed `<sha256>.json` evidence beside it. `atomic_write(path, content)` replaces a cache file whole; on a fetch, write the evidence first and the manifest last. `read_cached_evidence(directory, manifest_type, *, connector, connection_id, resource_id, label)` decodes `current.json` into the connector's manifest struct (any msgspec struct with `reference` and `sha256` fields; further fields come back whole), refuses `<label> cached identity/evidence is invalid; refresh the explicit reference` when the recorded identity differs or the digest is not 64 lowercase hex, re-hashes `<sha256>.json`, refuses `<label> cached evidence changed; refresh the explicit reference` on a mismatch, and returns the manifest and the evidence bytes.
- **Markdown story view.** For trackers that take Markdown descriptions. `tracker_story_markdown(story)` renders a `TrackerStoryContract` as the fixed view: the problem as written, then `## Acceptance criteria` with one `- ` item per criterion (continuation lines indented two spaces), then the link back (`[text](url)` when the server passed a URL), joined by blank lines. A tracker whose description takes another format (HTML, ADF, wiki markup) or that must show values literally renders its own.
- **Credential guard.** For every connector that creates tracker stories. Before any tracker request, `story_contains_credential(story, credentials)` reports whether any non-empty credential the connector holds appears in the story's title, its problem or any one criterion; on `True` the connector refuses in its own words and creates nothing.
- **Lifecycle move.** For `{to, from}` lifecycle config. `parse_move(move, where, *, refuse, shape, sources, name)` returns a frozen `Move(to, from_)` with the names stripped. It refuses with `refuse(message)`: `shape` when the move is not a mapping with exactly `to` and `from`, `sources` when `from` is not a non-empty list, `name` when a `to` or `from` name is blank or not a string. Each template takes `{where}`: the move's config path, or `<where>.to` / `<where>.from` for `name`.
- **Item tools.** For a tracker connector's `TOOLS`. `tracker_tools(connector_name, display_name, *, get_item, search, failure, empty_query, web_addresses)` returns two `read_only=True` tools: `<connector>_get_item` (parameter `reference`; a leading `@<connector>:` is accepted, so a search row's reference can be passed back) and `<connector>_search_items` (parameters `query`, `cursor`). `get_item(project_dir, reference)` returns a `TrackerItem` (an optional `opening`, printed first when set and absent by default, which Linear fills with the issue's Project; reference, title, description, status, url; `links` of `TrackerLink(relation, reference, title)` with the relation as the tracker words it; `comments` of `TrackerComment(author, time, body)`, every page), which `render_tracker_item` prints whole with no truncation. The search tool refuses an empty query, unless `empty_query` names what the provider lists for one (ClickUp: its configured List), then calls the connector's `SEARCH_REFERENCES` provider once as `(project_dir, query, cursor)` with no filters, so the provider's page size applies; `render_reference_page` prints one row per item (canonical reference, title, url), gives the cursor to pass when `next_cursor` is set, and says a page with `incomplete_reason` is incomplete, with the reason and any cursor. A `ValueError` (such as `decode_cursor`'s refusal) that is not a `HashdError` becomes `Error: <message>`; any other failure goes through `failure(project_dir, error)`, the connector's own `Diagnostic` mapper, and `tracker_tool_error` renders its title, detail, explanation and every help line; `run_tracker_tool(project_dir, failure, call)` is that mapping, which a connector's extra tool beside the two reuses. Handlers return these errors rather than raising, so the reason is not lost in the host's generic `Error calling <tool>` wrapper. An optional `web_addresses` sets the get-item tool's `ToolSpec.web_addresses`: a pure function of the destination setting text, beside `ACCOUNT_DESTINATION`, naming each web address form its reference reading accepts; the host answers them on `account_destinations` as `tool_addresses`, and `GET /connector-tools` appends them to the tool's description from the project's destination setting, running no connector code against the project.
- **Shared attachment.** For any lifecycle handler that may finish or remove an item on a terminal event. `attachment_sharing(event.facts)` returns how it reads the `ATTACHMENT_SHARED_FACT` (`attachment_shared`) fact, with the fact's raw value for refusal text: `shared` (`'true'`: another unfinished story still needs the item, so leave it), `unshared` (`'false'`: proceed) or `unknown` (absent or any other value: refuse in the connector's own words before any tracker write).

### Step 4: Add doctor checks

```python
# __init__.py (add)
def _check_health(project_dir):
    from hashd_client.connectors import DiagnosticResult
    from hashd_connector_linear.config import load_linear_config

    config = load_linear_config(project_dir)
    results = []

    if not config.api_key:
        results.append(DiagnosticResult("Linear auth", False,
            "no Linear account\n"
            "      sign in:  hashd connector login linear"))
        return results

    # ... API health checks ...
    results.append(DiagnosticResult("Linear auth", True, "authenticated"))
    # A tracker answer confirming a declared setting's value is refused:
    # name the setting, and list what the account can see when complete.
    # results.append(DiagnosticResult("Linear team", False, "no team ENG; teams: CORE, OPS", setting="team_key"))
    return results

DOCTOR_CHECKS = [_check_health]
```

A result's `message` says what the check read. `setting` is the declared
`CONFIG_FIELDS` key a failed check is about; set it only when the tracker's
own answer confirms that value is refused or invisible to the account, never
for an unreachable tracker, a rejected sign-in or an unreadable answer. A
list of alternatives in `message` must be complete; when the lookup fails,
keep the refusal and say the list could not be read. A save runs the same
checks on the settings it would write, and a result naming a setting refuses
the save: read settings through `load_project_yaml(project_dir)`, where the
host puts the proposed values, never from a copy kept across calls. A check
may be a generator yielding each result as it is read: at the deadline the
host is interrupted and keeps every result already yielded, so yield a
refusal before any further read, its list of alternatives included.

### Step 5: Add artifact resolution

```python
# __init__.py (add)
def _resolve(project_dir, refs, fetch):
    from hashd_client.connectors import ResolvedArtifact, ArtifactRef
    from hashd_client.connectors import get_connector_cache_dir

    cache_dir = get_connector_cache_dir(project_dir, "linear")
    cache_dir.mkdir(parents=True, exist_ok=True)
    results = {}

    for ref in dict.fromkeys(refs):
        # ... fetch/cache issue, build ResolvedArtifact ...
        pass

    return results

ARTIFACT_RESOLVER = _resolve
```

Now `@linear:LIN-42` resolves in prompts, chat, stories, ACs.

### Step 6: Add tools (optional)

```python
from hashd_client.connectors import ToolSpec

TOOLS = [
    ToolSpec(
        name="linear_search",
        description="Search Linear issues by text",
        parameters={"query": "Search text"},
        handler=_handle_search,
    ),
]
```

Tools are exposed to agents via MCP (agent stages) and prompt-based dispatch (`hashd chat`).

### Step 7: Add autocomplete (optional)

`GET /connectors/autocomplete` uses `LIST_CHOICES` when `list=<source>` names a declared setting or watch-filter source.

For reference completions, declare both `REFERENCE_ACTION` and `SEARCH_REFERENCES`. The connector searches with the caller's account and offers the first page of results. Each value is the item's `canonical_reference` after `@<connector>:`, described by its title (or its `resource_id` when it has none). A `search` action offers nothing until something is typed; a `browse` action lists with empty text. A person without an account for the project's destination is offered no completions and is told how to connect one, and a connector that takes your own account but no `SEARCH_REFERENCES` offers none.

### Step 8: Register as entry point

All connectors are discovered via the `hashd.connectors` entry point group. Register an entry point for your connector package, including workspace-local packages:

```toml
# your-package/pyproject.toml
[project.entry-points."hashd.connectors"]
linear = "your_package.linear"
```

### Step 9: Add cache strategy (optional)

```python
CACHE_STRATEGY = "snapshot"  # or "live" (default), or callable
```

### Install a private connector

A connector package you or a partner wrote is installed on your own server, from
its wheel, beside the release's connectors. List it in
`config/connector-packages.sha256` under the operations root (`~/.hashd` by
default), in the format `sha256sum` writes: a SHA-256, two spaces, and the
wheel's path. A relative path is relative to the list; blank lines and lines
starting with `#` are skipped.

```bash
cd ~/.hashd/config
cp ~/hashd_connector_acme-1.0-py3-none-any.whl .
sha256sum hashd_connector_acme-1.0-py3-none-any.whl >> connector-packages.sha256   # macOS: shasum -a 256
```

Then re-run the installer. Every install and upgrade adds the listed wheels
(`install.sh`, `hashd upgrade` and, for a source checkout, `./setup.sh`); a
package installed any other way is gone after the next one. To update a package,
replace its line; to remove it, delete the line. Then re-run the installer.

Before it replaces anything, the installer checks each wheel against its SHA-256
and installs all of them beside the new release in a scratch directory. If one
is missing, has changed or cannot be installed beside that release, the upgrade
stops, names it, and leaves the installed hashd running. An upgrade that goes
through releases in between checks every one of them first. The check does not
run the connector.

- **Trust.** A connector runs with the server's rights and is not sandboxed. Only
  install a package you trust with everything the server can read and do.
- **Between releases.** A private connector can rely on the connector surface this
  document describes. It can still change; the release notes say when a change
  breaks connectors. Test your package against a release before you upgrade.
- **Backups.** `config/` is in every hashd backup, so wheels kept beside the list are too.

### What you get for free

Without writing any integration code in core:

- `hashd doctor` validates your config and runs your health checks
- `@linear:ref` resolves in every prompt surface
- Your tools appear in MCP and chat
- Autocomplete works in TUI and CLI
- Cache snapshots work at provisioning time (if strategy="snapshot")
- Your connector is removable: delete the directory, everything else keeps working

---

## 10. Open Questions

1. **Inbound changes.** Resolved: no automatic inbound sync. Operators reference external artifacts on demand with `@connector:ref`.
2. **Safety flags.** `MODIFIES_EXTERNAL` now gates the connector host's `sync_apply` writes (outbound story notes). `modifies_code`, and gating autonomous execution on either flag, remain deferred.
3. **TOOLS_ALWAYS_LOAD.** Provision for tools that load on every invocation regardless of `@` refs (e.g., a linter). No use case yet.
4. **Plugin architecture.** Rename "connector" to "plugin"? Event handlers vs daemons? Lifecycle hooks? Third-party sandboxing? Revisit when community connectors emerge.
