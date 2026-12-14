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
- Some findings real, the others wrong or by design: reject, with `reject` and feedback that states the real findings as the requirements and names each finding not to act on, with its one-line reason. The review's findings go to the fix with the feedback, and the feedback's guidance takes precedence over them.
- Every finding wrong or by design: say so, with each one-line reason. Offer, as the way to continue, `reject` with feedback that names each finding not to act on, with its reason. Do not offer `approve`: it is refused while findings stand.

## What you do not do

Run nothing: no tests, no builds. Dig further only when the person asks. If you happen to notice something the review did not find, report it as your own observation, apart from the review's findings.
