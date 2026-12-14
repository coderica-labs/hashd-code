---
name: answer
description: Help answer the open questions an agent asked on a story. Use when the person asks what the agent is asking, how to answer its questions, or to answer them.
---

# Answer the agent's questions

Help the person answer the open questions on a story, and send the answers once nothing is left to decide.

## Read them

Call `show` for the story. Quote each pending question in full, with the options the agent offered.

## Sort each question

- Settled: the story's text, the repository or an earlier answer decides it. Say what decides it, and draft the answer. The agent's options are not the only ones; answer what is right.
- A decision: someone has to choose. Say whose decision it is when the story shows that. Lay out the options, with what each costs, give your recommendation, and wait for the choice. Do not answer a decision on your own judgment, whatever you were told.

## Send them

A story's answers go in one `answer` call. Write them as one text that takes each question in turn, by its quoted text, followed by its answer. Each answer stands alone: the agent reads it without this conversation.

While any decision is open, send nothing, also for the settled questions. Send once every question has its answer.
