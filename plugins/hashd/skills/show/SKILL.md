---
name: show
description: Explain where a hashd story or workstream stands and what to do next. Use when the person asks why a story or workstream stopped, is blocked, failed or waits on them, what needs them, or what the next step is.
---

# Show where a story stands

Use hashd's read tools to explain why a story or workstream stopped and what the person can do next. Read; do not act.

## Find the story

If the person names a story (STORY-0123, BUG-0123, or just 123) or a workstream, go straight to it. If they ask what is waiting on them, or name nothing, call `list` with needs_me set to true: each row says which story waits and why. When more than one waits, say which ones and ask which to look at, or take them in turn.

## Read where it stands

Call `show` for the story. Report, in this order:

1. Its stage and runtime status, as the server gives them (for example implementing / blocked). Do not work out a status of your own.
2. The stop: the standing error's title and detail, word for word where they are short. This is the reason it stopped.
3. Any pending questions, quoted in full, because the person has to answer them.
4. The actions on offer: each available action by its label, and each refused one with the reason the server gives.

When the stop or the person's question needs more than that, read further:

- `log` for the timeline, newest first. The failure entry sits near the top; read older pages only when the stop's cause comes earlier.
- `review` when the stop is a review that asked for changes: read its findings and the standing rulings on its concerns.
- `diff` when a finding or the failure points at changed code: start with the counts, then name one file or one commit to read its content.

## Give the next step

Give the next step from what the server returned, not from your own guess:

- The answer's next_steps are the server's own next steps. Pass them on in the order given. They already carry each standing error's help lines that apply now; do not add help lines of your own from current_errors.
- When steps_withheld is true, work is in flight: a retry, or a wait for a runner slot. The standing error is the last attempt's, and its help is not a step now. Say what is running or waiting instead. The one exception is a story error listed by its position in offered_error_indices: it does not depend on that work, and next_steps carries its help.
- Only an action the server offers as available is a step the person can take now. Name it by its label. A refused action is not a step; give its reason instead.
- If nothing is offered and there are no next steps, say so plainly and say what the story is waiting for.

## Do not act

Call only the tools named above; each of them only reads. Do not call any tool that changes something, even when the next step is plain and the person seems to want it done. Tell the person what the step is and leave it to them to take it.
