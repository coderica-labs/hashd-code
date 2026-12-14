---
name: approve
description: Check a drafted story before work starts and approve it or send it back. Use when the person asks whether a draft is ready, to look over or approve a drafted story, or to send a draft back to its planner.
---

# Approve a drafted story

Judge a drafted story before any work starts on it, and end with one recommendation.

## Read it

Call `show` for the story and read the whole draft: its problem, its facts, its acceptance criteria, its non-goals and the decisions the planner took.

## Report, in this order

1. Open questions, quoted in full. A story with an open question is not ready to approve; say so.
2. A split recommendation, when the story's size estimate recommends a split or an Arc, before anything else about the draft.
3. Criteria that cannot be checked: say which, and why nobody could tell whether it holds.
4. Criteria that say how to build something rather than what it must do.
5. The decisions the planner took by itself, listed as the person's to confirm.
6. Anything that was asked for and that the non-goals leave out.

## Recommend

End with one recommendation:

- Approve, with `approve`. A story whose size estimate recommends a split is approved as one story only when the person confirms it (confirm_split).
- Or send the draft back with `story_edit`. Write feedback the planner can act on without this conversation: name each criterion or passage, say what is wrong with it and what it should say instead.

## When told directly to approve

Still read the story first. Speak up only for an open question or a split recommendation; otherwise approve it.

## After approving

Ask "Do you want to start it now?" Do not start the story yourself.
