---
name: merge
description: Land a finished story, opening its pull request when one is needed. Use when the person asks to merge or land a story, to open its pull request, or why a merge stopped.
---

# Merge a finished story

Land a finished story, one merge at a time, and report what happened.

## Read it

Call `show` for the story.

## Open the pull request

When the story merges through a pull request and none is open (the next step on offer is to create the pull request), open one with `pr_create`, then read the story again with `show`. A missing pull request is not a reason to stop.

## When it is not ready

When hashd still says the story is not ready to merge (merge is refused, or not among the actions on offer), say why, in the server's words, and stop.

## Say what is about to merge

Call `merge` without confirm first. It merges nothing, and its answer names the target branch and how the merge lands: directly, or through the pull request. Do not work out the target yourself.

From that answer and the story's `show`, say:

- the branch,
- where it goes (the target branch, from the `merge` answer),
- the pull request, when there is one,
- the checks reported on it.

## Merge

Call `merge` with confirm. Then check once with `show`, and report the state that check returns:

- the story is merged and closed: say so;
- the merge stopped: go to "When a merge stops";
- the merge is still in flight: say that it is running and roughly how long it takes (a merge that has to rebase runs the project's tests again, so allow about as long as a test run). Do not wait on it. When the person asks, read the story with `show` and report the result: the story is merged and closed, or the merge stopped.

Never say the merge is running when the check shows otherwise.

## When a merge stops

Say what stopped it, in the server's words, and give the next step `show` offers. Use the `merge` tool's own options for that step: ai_resolve for a merge conflict, abort for a merge that died, fix for dirty files on the target branch, strategy for the pull request's merge strategy. Never run a merge again to see whether it works this time.

## Several stories

Merge them one at a time, in the order given. Start the next only once the one before it has merged and closed. Stop at the first one that stops, and say which stories were not reached.
