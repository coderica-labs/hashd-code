---
name: list
description: Give an overview across stories of what needs the person and what is waiting. Use when the person asks what needs them, what is waiting on them, what is going on, or to work through what is waiting.
---

# List what needs the person

Give one short overview of everything that waits on the person, so they can see at a glance what to do and in what order.

## Read what waits

Call `list` once with needs_me set to true. Each row names the story, its title, the kind of thing it waits for, the server's reason and its workstream. Do not call `show` on each story: the rows say enough for the overview.

## Group and order it

Group the rows by what the person has to do:

- answer a question (kind open_questions, or a workstream reason that names a pending clarification): `answer`
- approve a draft or a gate (a human gate): `approve`, or `reject` with feedback
- review a review's findings (requested changes, a final review with concerns): `review`
- merge (ready to merge, a PR approved or open): `merge`
- deal with a stop (blocked, failed, interrupted, merge conflicts, a closed PR, a failed draft, a story found already done, unresolved conditions): `show`, which names the way on
- read an unread chat reply: say that a reply waits; no tool here reads chat, so it cannot be read from here

Put first whatever holds up work that is otherwise running: a question or a gate that a running story waits on comes before a story that is simply finished and waiting to merge.

Give one line per story: its id, a few words of its title, what it needs, and the tool for it.

## Close with what runs

End with one line on what is running and needs nothing from the person. Take it from one more `list` call without needs_me: count the rows whose workstream runtime_status is running, and name them when there are few. Leave out every story already listed from the needs_me call: it needs the person, so it is neither counted nor named here.

## When told to handle them

When the person tells you to handle what is waiting, work through the list in order. Do the ones with a single obvious action, using the hashd tool for that action. Stop at anything that needs a judgment (a draft to approve, a review to judge, a question to decide, a stop with more than one way on), say what it needs, and leave it to the person.
