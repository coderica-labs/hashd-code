---
name: discover
description: Find the next work to start from the project's suggestions. Use when the person asks what to work on next, what is suggested, to find new work, or to claim a suggestion.
---

# Find the next work

Show the person which suggested work can start, and turn the one they pick into a story.

## Read the suggestions

Call `plan_list`. Say which suggestions can be claimed now, and for each of the others what it waits on. Name each suggestion by its S-<id> label and its title.

## When there are none

Offer to run discovery. When the person agrees, call `plan_discover` once, then report its progress and its result from `plan_status`: running, or how many suggestions it found, or why it failed or found none.

## Claim one

Read the suggestion with `plan_show` before claiming it. Then call `plan_claim`: it turns the suggestion into a story, which waits in draft for the person to approve.

Told to claim a suggestion, claim it. Asked what is next, list the suggestions and offer to claim one; do not claim it yourself.
