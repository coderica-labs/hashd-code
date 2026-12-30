# Linear issue references

Read Linear issues through Linear's GraphQL API using `@linear:ENG-123` in reference-enabled planning inputs. A reference is the issue's identifier, its team key and number; a lower-case team key is read as upper case. There are no connector commands or synchronization jobs; the only remote writes are notes, an Arc child's parent and prerequisites, tracker-story issues and lifecycle state moves (below).

Point the connector at your workspace, then store your own Linear account for it:

```bash
hashd connector linear configure --set workspace=acme      # the <key> in linear.app/<key>
hashd connector linear configure --set team_key=ENG        # for the picker and story creation
hashd connector login linear --destination acme --method "Personal API key"
```

Sign in with a personal API key, created in Linear under Settings > Account > Security & access. It begins with `lin_api_` and is sent as issued (`Authorization: lin_api_...`). There is no OAuth sign-in. Signing in again replaces the stored account. Your account is encrypted at rest, scoped to you and never shown again; the settings stay readable through the existing authorized configuration APIs. `--destination` takes the workspace URL key or the `https://linear.app/<key>` URL; both are stored as the key.

## Settings

| Setting | Required | What |
| --- | --- | --- |
| `workspace` | yes | The workspace URL key, the `<key>` in linear.app/`<key>`. Your account is stored for it. |
| `team_key` | no | A team key such as `ENG`, for the picker and the team a story's issue is created in. Typed references resolve in any team of the workspace without it. |
| `link_back` | no | `true` or `false`: whether an issue created for a story links to the story's page in hashd's Web UI. Unset is `true`. |

## The workspace check

A Linear API key belongs to one workspace, which cannot be read from the key at sign-in, so the workspace is a setting and the account is stored for it. Every read asks Linear for the key's own organization (`organization { urlKey }`) in the same request as the issue, and refuses everything in the answer unless that URL key is the configured `workspace`. A cached read checks it again from the same stored bytes.

## What a reference reads

The artifact is the complete returned GraphQL answer: the key's organization URL key and the issue's identifier, title, Markdown description, state, team, assignee, labels, URL and `updatedAt`. It is readable in full preview and supplied to the planner, with its producer digest verified by the shared capture boundary. Comments, attachment files and linked documents are **not** fetched. The verified workspace and the identifier identify the issue and `updatedAt` is recorded as its version. An issue moved to another team answers under its old identifier with a new one; that read is refused and names the new identifier to reference instead. The issue link is shown only when Linear returns a `https://linear.app/<workspace>/` URL.

The key goes only to `https://api.linear.app/graphql`. Redirects are not followed. Rate-limit refusals (HTTP 429, or Linear's `RATELIMITED` code) and a rejected key are reported as such; other refusals name Linear's error codes, never its messages. An answer that contains the key is refused. Failed refreshes do not silently use an old successful response.

hashd checks whether a stored copy of an issue is still current (`READ_VERSIONS`) by reading its `updatedAt` live by identifier, with the same workspace and moved-issue checks; Linear documents no code for a missing or hidden issue, so a refusal reads as could not be checked, never as lost access.

## Notes

hashd posts story notes and pull-request links to an issue already attached to a story (`SYNC_BACKEND`). A note is a Markdown comment (`commentCreate`); a pull-request link is a native Linear attachment on the issue (`attachmentCreate`, titled "Pull request"), not a comment. Neither touches the issue's state, and neither creates, closes or reopens an issue. An identifier can exist in more than one workspace and a mutation cannot select the organization, so each write first looks the issue up by its stored identifier with the same workspace and moved-issue checks as reads, sends no mutation if either fails, and then writes to the issue id that lookup returned. A write counts only when Linear answers `success: true`. When no connection was made, the refusal says nothing was posted; a timeout, a dropped connection, a 5xx or a reply that repeats the key says the note may or may not have been posted and to check the issue before posting it again. Nothing is retried.

## Arc children

The connector declares `CREATE_STORY_PARENT`, so the project's **Create child work items** setting (`create_children`) is offered for it, and when an applied Arc decision links its children in Linear, hashd relates each child's issue (`link_parent` and `link_dependency` on `SYNC_BACKEND`). `link_parent` makes the child a sub-issue of the Arc's issue (`issueUpdate` setting `parentId`); `link_dependency` records that each sibling the child directly depends on blocks it (`issueRelationCreate` of type `blocks`, from the sibling to the child). Each reads the child's issue whole, every relations page followed, with the workspace and moved-issue checks, and writes nothing when the relation is already there, so a repeat is a no-op. Each write looks both issues up by identifier and sends one mutation to the ids those lookups return, counted only on `success: true`, with the same not-sent and may-have-changed wording as notes. Nothing is retried.

`link_parent` resolves both Linear issue ids first and reads the child's current parent last, immediately before the `issueUpdate`. Linear's `issueUpdate` has no conditional write or expected-parent precondition, so a parent set on the child by someone else between that read and the write cannot be prevented atomically. A child already under another parent is refused and left where it is, naming that parent. To put it under the Arc's issue, remove the existing parent and add the sub-issue relation in Linear itself: linking the story again with `hashd story link` writes no relations.

## Lifecycle

A project subscribed to lifecycle events (`linear.events.subscribe`) moves the attached issue's workflow state (`EVENT_HANDLER`, `lifecycle.py`, with ClickUp's rules). By default `story_implemented` moves an unfinished issue to its team's sole `completed` state and `story_abandoned` to its sole `canceled` state; no such state is a successful no-op and several are refused, naming the setting to configure. Every other event, `story_closed_by_person` included, moves only when mapped. A mapping replaces the default and is keyed by the team key Linear reports on the issue itself, not by `team_key` or the identifier's prefix:

```yaml
linear:
  lifecycle:
    ENG:
      workstream_pr_link: {to: In Review, from: [Todo, In Progress]}
      story_implemented: {to: Done, from: [In Progress, In Review]}
```

State names resolve against the team's states ignoring case; a name that matches none or several is refused. An issue in a `completed` or `canceled` state is left alone. Only the story's terminal events may move an issue to one, and only when `attachment_shared` is `"false"`. Each move reads the issue, its state and its team's states with the workspace and moved-issue checks, then makes one `issueUpdate` on the issue id that read returned, counted only on `success: true`, with the same not-sent and may-have-changed wording as notes. Nothing is retried.

## Tracker stories

`hashd story link STORY-xxx ENG-123` links a story to an existing issue. `hashd story link STORY-xxx` finds the issue stamped for the story, else creates one in `team_key` (`CREATE_STORY`). The stamp, such as `hashd:petshop:STORY-0042`, is a line of its own at the end of the issue's description, not a label: Linear labels are persistent workspace or team objects, so none is applied or created. The lookup reads every page of the workspace's issues whose description contains the stamp, archived ones and other teams included, so an issue moved to another team still counts; only a description line equal to the stamp matches. One match is linked; two or more are refused, listing their identifiers, and nothing is created. With no match, the team id for `team_key` is read and the issue is created with the story's title and, as its Markdown description, the problem, the acceptance criteria and, with `link_back` on, the line linking back to hashd, then the stamp. Each lookup checks the key's organization against `workspace` first, as reads do, since a mutation cannot select it. Setting `team_key` is required to find or create. When no connection was made, nothing was created; a timeout, a dropped connection, a 5xx or a reply that repeats the key says the issue may or may not have been created, and running `hashd story link STORY-xxx` again finds it by its stamp. Nothing is retried.

Provider HTTP calls use the shared 130-second API failsafe for each network phase, as the other connectors do.

## Doctor

`hashd doctor` reports the `linear` configuration as the connector loads it, that the API key signs a person in (`viewer`), that the key's organization is the configured workspace, and, when `team_key` is set, that the workspace has that team. Each failure names the command that fixes it: `hashd connector login linear --destination <workspace>` or `hashd connector linear configure --set KEY=VALUE`. The request shapes follow Linear's published GraphQL schema.

Live suite: set `HASHD_LIVE_LINEAR=1` and the settings listed at the top of `tests/live/test_live_linear.py`, then run `uv run --project packages/hashd-connector-linear --group dev pytest packages/hashd-connector-linear/tests/live -v`.

Provider contracts: [GraphQL API](https://linear.app/developers/graphql), [rate limiting](https://linear.app/developers/rate-limiting).
