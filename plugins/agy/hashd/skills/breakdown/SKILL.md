---
name: breakdown
description: Check a story's commit plan before any code is written. Use when the person asks to look over, check or approve the commit plan or breakdown of a supervised run, or what the agent is about to build.
---

# Check a commit plan

Judge the commit plan of a supervised run before any code is written, and end with one recommendation.

## Read it

Call `show` for the story with details set to true. Each planned commit then comes with its guidance and the criteria it serves, which this check needs; without details a commit is only its title.

## Report, in this order

1. Open questions, quoted in full.
2. For each acceptance criterion, the planned commit that delivers it.
3. Criteria that no commit covers, and commits that serve no criterion.
4. Ordering: each commit must stand on what the commits before it built. Name any commit that relies on something a later commit adds.
5. Every name the plan introduces that a person will type or read: commands, flags, routes, fields, settings, on-screen text. List them as the person's to confirm.

Judge coverage and names from the commits' guidance and linked criteria, not from their titles alone.

## Recommend

End with one recommendation:

- Approve the plan, with `approve`.
- Or reject it, with `reject` and feedback that names each commit or criterion at fault and what it should be.

When the plan is wrong at the root (the criteria themselves are wrong, not the commits), you may suggest `replan`, saying why. Do not call it: leave that to the person.

## After approving

Say that implementation continues from the approved plan.
