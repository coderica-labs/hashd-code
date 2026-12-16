---
name: review
description: Judge a review hashd has already made of a story's work and decide whether to approve or reject. Use when the person asks what a review found, whether its findings are real, or whether to approve or reject reviewed work.
---

# Judge a review

Judge the review that exists. You are not the reviewer: do not review the code yourself.

## Read it

Call `review` for the story: its verdict, its confidence and each finding. For each finding, call `diff` for only the part that finding points at, by its file or its commit. Do not read the whole diff.

## Judge each finding

For each finding, say whether it is:

- real: the code does not meet a criterion or is wrong;
- by design: the story or a standing ruling asked for exactly this;
- wrong: the finding misreads the code.

Give each a one-line reason that names the criterion or the line of code it rests on. Judge nits the same way.

## Recommend

- No findings: approve, with `approve`.
- Every finding real: reject, with `reject` and feedback that gives each finding as a requirement.
- Some findings real, the others wrong or by design: reject, with `reject`, giving in dismiss each finding not to act on, by its reference from `review`, with its one-line reason, and feedback that states the real findings as the requirements.
- Every finding wrong or by design: approve, with `approve`. What its feedback does depends on the story's gate, as `show` gives it:
  - At a final review with concerns (final_review_with_concerns) with findings still open: set confirm and give feedback with each one-line reason; that feedback is recorded as the reason each open finding is set aside. When every finding is already set aside, give no feedback: it has nothing to attach to and the approval is refused.
  - At a per-commit review: feedback is guidance handed to the agent for the work that follows, not a ruling on any finding. To record why a finding is set aside, call `acknowledge` for it first, then approve.
- When the person wants one finding set aside without deciding the gate: `acknowledge`, with its reference and its one-line reason.

## A review bot's findings

A review bot's comments on the story's PR are not in `review`'s answer: you cannot list them, and you cannot set them aside one by one. A reject while the PR is open sends every open one to the fix. To steer the fix, say in the feedback which of them to act on and which not to.

## What you do not do

Run nothing: no tests, no builds. Dig further only when the person asks. If you happen to notice something the review did not find, report it as your own observation, apart from the review's findings.
