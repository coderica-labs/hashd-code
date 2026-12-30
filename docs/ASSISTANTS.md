# Connect an assistant to hashd

The Claude Desktop extension serves conversations. Claude Code, Code sessions and Codex keep their own server list: on a computer where hashd is signed in, add hashd with [one line](#on-a-computer-where-hashd-is-signed-in); from another computer, [Connect by URL](#connect-by-url). Either way, the connected assistant gets hashd's skills from the server through the `skill` tool; the plugin in [Install hashd's skills](#install-hashds-skills) is optional.

Claude Desktop can read your hashd server: stories, diffs, reviews and logs, in every project you can see.

You add the hashd extension to Claude Desktop by dragging in `hashd.mcpb`. Nothing else is installed on the computer running Claude Desktop.

## Before you start

- hashd is running and you are signed in.
- Claude Desktop is on a computer that can reach the hashd server.

## Step 1: Get the extension

Use whichever of the three you have at hand. Each gives you `hashd.mcpb`. Like a join link, it contains the one-time key. Keep it private and install it within 10 minutes. On POSIX, the CLI and TUI save it readable only by you, including when replacing a download. Your browser sets its own download permissions.

**From the Web**
1. Open **Settings → Integrations → MCP (AI Assistants)** (in the classic Web, **Settings → Server → Network access**).
2. In the **Claude Desktop** block, check the **Address Claude Desktop uses**. Change it if Claude Desktop reaches this server at another address.
3. Choose **Connect Claude Desktop**, then **Download hashd.mcpb**.

**From the command line**

    hashd mcp setup --mcpb

hashd shows where it saved the extension and which address it reaches:

    Saved /home/you/Downloads/hashd.mcpb (reaches https://hashd.example.com:1337)
    hashd.mcpb works once, and for 10 minutes.

- **Another computer:** by default the address this machine reaches the server at; give another with `--address` when Claude Desktop runs on another computer.
- **Another folder:** add `--out <path>`.
- **hashd in WSL:** the output also shows where Windows finds hashd.mcpb.

**From the TUI**
1. Open **Settings → Integrations → MCP (AI Assistants)** and choose the Claude Desktop action.
2. Confirm or change the address.
3. The dialog shows where `hashd.mcpb` was saved and which address it reaches.

## Step 2: Add the extension to Claude Desktop

1. In Claude Desktop, open **Settings → Desktop App → Extensions**.
2. Drag `hashd.mcpb` onto the page ("Drag .MCPB or .DXT files here to install") and confirm the install.
3. Start a new chat. The hashd tools are available in chats started from now on.

## Step 3: Allow the tools

The first time Claude uses a hashd tool, it asks for permission. Allow the hashd tools. Claude can ask you before it calls `answer`, which answers a story's open questions as you, `approve`, which approves a story or decides its gate as you, with your feedback, `reject`, which rejects a story's work at its gate with your feedback as you, and can also set findings aside with their reasons, as `hashd reject --dismiss` does, `acknowledge`, which records a finding as set aside with your reason as you, as `hashd workstream acknowledge` does, `story_edit`, which sends a drafted story back to its planner with your feedback as you as `hashd story edit -f` does and answers once the edit is dispatched, `story_split`, which asks a story's planner as you for a proposal splitting it into smaller stories, as `hashd story split` does without criteria, with your optional feedback as guidance, and answers once the request is dispatched without splitting anything: Claude reads the proposal and its progress with `show`, and accepts, declines or revises a waiting proposal with `answer`, as you decide, `story_arc`, which asks a draft or approved story's planner as you for an Arc proposal, as `hashd story arc` does, with your optional guidance, or, once a proposal waits for review, for a revised proposal, as `hashd story arc revise` does, with guidance it then requires; it is refused for anyone but the story's owner and wherever `hashd story arc` refuses, changing nothing, and answers once the request or revision is dispatched without approving anything: Claude follows its progress and reads the whole proposal, its children by key in order and the keys each depends on, with `show`, and never calls `story_arc` again to learn whether a request took effect, `run`, which starts or continues a story's work as you as `hashd run` does and answers once the work is dispatched, `plan`, which files a story or bug as you as `hashd plan story` / `hashd plan bug` do, with a title and text, and answers once planning is dispatched, `merge`, which merges a story's workstream into its target branch as you as `hashd merge` does, directly or through its PR, once you set its `confirm` input, takes `fix` and `strategy`, and answers once the merge is dispatched, and without `confirm` aborts a dead merge with `abort` or resolves a merge conflict with `ai_resolve`, as `hashd merge --abort` and `--ai-resolve` do, `pr_create`, which opens a story's PR as you as `hashd pr create` does and answers once creation is dispatched, `rebase`, which rebases a story's branch onto its recorded base as you as `hashd rebase` does, rewriting its history and force-pushing it when it is published, once you set its `confirm` input, and answers once the rebase is dispatched, `reset`, which redoes a story's implementation from a clean base as you as `hashd reset` does, dropping its committed micro-commit code and uncommitted edits and closing its open PR, once you set its `confirm` input, and takes `feedback` for the implementer, `replan`, which discards a story's implementation and returns it to planning as you as `hashd replan` does, once you set its `confirm` input, and takes `feedback` for its planner, `plan_discover`, which starts a project's discovery as you as `hashd plan discover` does and answers once discovery is dispatched, `plan_claim`, which files a story from a suggestion as you as `hashd plan claim` does, given its S-<id> label, and answers once planning is dispatched, or `close`, which abandons a story as you as `hashd close` does, closing its workstream and removing its worktree, once you set its `confirm` input, and takes `force` to close a story whose PR is open along with that PR; approving a story whose size estimate recommends a split or an Arc, or over a final review's open findings, takes its `confirm` input.

## Step 4: Try it

Open a new chat and ask:

> What needs me in hashd?

Where the client shows a server's commands, hashd offers two:

- `standup` reports, across every project you may see, three parts for the 24 hours before you ask: Done (what finished), In progress (what moved and where it stands) and Needs you (what waits on you, and why). It only reads, through the same tools.
- `plan` files the work you have been discussing: it checks for an existing story, shows you the draft, and files it through the `plan` tool after you agree.

Every answer hashd sends an assistant is limited to 87,500 bytes. An answer that fits is sent whole; a larger one is cut at whole entries and says so in the answer itself, naming the request that reads the rest: a paged read names the call for the next page, a list names the per-project list calls for the projects left out, and anything without paging names the `hashd` command that shows it whole. One gap is reported rather than paged: a single project's finished history that does not fit keeps its newest rows and says how many older rows were left out, because no request reads them today.

## Attaching hashd to a conversation

Besides calling tools, an assistant can attach hashd references to a conversation, where the client offers them: a story, its current review, its diff, its plan and its open questions. Each is addressed by project and story id (STORY-0042, BUG-0042 or 42), for example `hashd://myproject/story/STORY-0042`, with `review`, `diff`, `plan` or `clq` in place of `story` for the parts. Each reference's content is the matching tool's answer: the show tool's for a story, its plan and its open questions, and the review and diff tools' for the review and diff. Each visible project's requirements and spec documents can be attached too, addressed by project, for example `hashd://myproject/reqs` or `hashd://myproject/spec`; their content is what `@reqs` and `@spec` load in chat, and a project whose spec mode keeps those documents out refuses them the same way. The client's list of references holds your visible stories: first what waits on you, in the order the list tool's needs-you read gives it, then the rest, newest activity first. A story that is not listed, an implemented one for example, can still be attached by its id. In a client that asks for completions, a reference's story id completes by the start of the story's id in any accepted form or by the start of words in its title, and its project by the start of the project's name, from the stories and projects the list offers you.

## See or remove the connection

Claude Desktop appears as a paired device named **MCP · Claude Desktop on <computer name>**, marked "assistant".

| To | Do |
|---|---|
| See it | Web or TUI: **Network access → Paired devices**. Command line: `hashd network status` |
| Remove it | Choose **Revoke** next to it, or run `hashd auth delete <id>` |

Removing it ends Claude's access at once. Otherwise the connection stays until you remove it.

## Troubleshooting

| What you see | What to do |
|---|---|
| "The Claude Desktop extension was not accepted" | Get a fresh extension in hashd **Settings → Integrations → MCP (AI Assistants)**, and install it within 10 minutes. |
| Claude cannot reach hashd | The extension points at an address this computer cannot reach. Get the extension again with an address it can reach. |
| "MCP refused Host …" | The address is not one this server lists. In **Settings → Network access**, use the Public URL or one of the listed addresses. |
| "hashd.mcpb could not be saved" | Choose another place with `--out <path>`. |


## On a computer where hashd is signed in

| Client | Connect |
|---|---|
| Claude Code | `claude mcp add --scope user hashd -- hashd mcp serve` |
| Codex | `codex mcp add hashd -- hashd mcp serve` |

The assistant starts `hashd mcp serve`, which passes its requests to the server you are signed in to, as you. No address, certificate or browser sign-in. `hashd mcp setup --http` and **Settings → Integrations → MCP (AI Assistants)** (Web and `hashd watch`) show these lines too.

## Connect by URL

From another computer, copy a reachable HTTPS address from **Settings → Network access** and append `/mcp`. Use that same address for sign-in and later connections.

If hashd uses its own certificate, trust its CA certificate (`~/.hashd/tls/ca.crt` by default) in the browser used for approval, and set `NODE_EXTRA_CA_CERTS` to it before launching Claude Code, or `SSL_CERT_FILE` to a CA bundle containing it and your usual roots for Codex.

`hashd mcp setup --http`, and **Settings → Integrations → MCP (AI Assistants)** on the Web and in `hashd watch`, show each line below with the address filled in and, when hashd uses its own certificate, the certificate to save and each setting with its path.

| Client | Connect |
|---|---|
| Claude Code or a Code session | `claude mcp add --transport http --scope user hashd https://<host>:<port>/mcp`, then open a new session; in `/mcp`, select **hashd** and authenticate if asked. |
| Codex | `codex mcp add hashd --url https://<host>:<port>/mcp`; if sign-in is required, `codex mcp login hashd`. |

Solo on loopback can connect immediately. When sign-in is required, the browser opens hashd. Sign in, check the assistant and return address on **Connect an assistant?**, then choose **Allow** to grant access to projects you can see. **Cancel** returns to the assistant without granting access.

An approved assistant appears in **Settings → Network access → Paired devices** with its return address. Choose **Revoke** there to end its access and renewal.

## Install hashd's skills

hashd's skills tell your assistant how to drive a story with the hashd tools:

- `show`: explains why a story or workstream stopped and what you can do next, and only reads.
- `list`: gives an overview across stories of what needs you and what is running.
- `approve`: checks a drafted story before work starts, and approves it or sends it back to its planner.
- `breakdown`: checks the commit plan of a supervised run before any code is written.
- `review`: judges the findings of a review hashd already made, and recommends approve, reject with the wrong findings set aside, or setting a finding aside with `acknowledge`. It cannot list a review bot's PR comments: a reject sends every open one to the fix, and its feedback is how to steer it.
- `answer`: helps you answer the agent's open questions on a story.
- `merge`: lands a finished story, opening its pull request when one is needed.
- `plan`: files new work as a story or bug, after checking that no story already covers it.
- `discover`: finds the next work from the project's suggestions and claims one as a story.

An assistant connected to your server, by any of the ways above, already has them: the server's `skill` tool lists hashd's skills and serves each one whole, as the server you connect to carries it. The plugin, published in `coderica-labs/hashd-code`, is optional: it installs the same skills in Claude Code, Codex or agy.

The plugin takes your server's address from `HASHD_MCP_URL`, the full address from [Connect by URL](#connect-by-url), for example `https://localhost:1337/mcp`. Trust hashd's certificate the same way as there (`NODE_EXTRA_CA_CERTS`, `SSL_CERT_FILE`).

| Client | Install |
|---|---|
| Claude Code | Set `HASHD_MCP_URL=https://<host>:<port>/mcp` before launching Claude Code. In Claude Code, run `/plugin marketplace add coderica-labs/hashd-code`, then `/plugin install hashd@hashd`. From the shell: `claude plugin marketplace add coderica-labs/hashd-code`, then `claude plugin install hashd@hashd`. |
| Codex | Run `codex plugin marketplace add coderica-labs/hashd-code`, then `codex plugin add hashd@hashd`. Codex cannot take the server's address from a variable, so its plugin holds the skills only: connect the server with `codex mcp add hashd --url https://<host>:<port>/mcp`, as in [Connect by URL](#connect-by-url). |
| agy | Run `agy plugin install https://github.com/coderica-labs/hashd-code/tree/main/plugins/agy/hashd`. agy does not read `HASHD_MCP_URL` from the environment: open `/plugin`, fill in `HASHD_MCP_URL` on the hashd plugin's page, then turn the plugin on. |

The Claude Code and agy plugins carry the `hashd` server entry, so use either the plugin or an `mcp add` line from above, not both: both register a server named `hashd`. For Codex, use both lines: the plugin for the skills, `codex mcp add` for the server.
