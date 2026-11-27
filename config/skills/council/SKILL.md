---
name: council
description: Run a review or hill climb through three models — GLM 5.3 Flash, DeepSeek V4.1 Flash and MiMo v2.6 Flash — and loop until every member scores the work 9/10 or better, or the run plateaus. The members are free or near-free, so rounds cost pennies and there is no spend cap. Trigger this if the user says "council", "council this", "put it past the council", "have the council grade/improve X", or asks for multi-model review before committing to an answer.
---

# Council

Three models review. Each scores the work out of 10. Your agent fixes what they
flag and requests a fresh review. Repeat until every member scores 9/10 or
better, or two rounds in a row bring no improvement — then report the plateau
honestly.

The members are deliberately cheap: free or near-free models, chosen so a long
loop costs pennies. There is no spend cap. The tradeoff is real: a 9 from this
bench is not a 9 from a frontier model, so use the council to find and fix
weaknesses, not to certify quality.

## The seats

Three fixed seats, one model per family, so three seats are three opinions and
not three checkpoints of one model:

| Seat | Model |
| --- | --- |
| 1 | `opencode-go/glm-5.3-flash` |
| 2 | `opencode-go/deepseek-v4.1-flash` |
| 3 | `opencode-go/mimo-v2.6-flash` |

If the user's instructions name council members, use those. If a seat cannot be
reached, report it and carry on with the seats that answered; do not silently
substitute. Personal seat settings belong in the user's `AGENTS.md`, not here.

## Spawning members

The seats run on this agent's own provider, so spawn each one as a subagent with
its model set explicitly — one subagent per seat, all three in one batch, since
they are independent. Never route members through other providers.

Give each member the request and the relevant context: the code, the plan, or
the text under review. Review members are read-only — they report findings and
a score, and they do not edit. Tell them to stay on the task and not to use
tools.

Do not wait idle. When a result arrives, check its findings against the work at
once and decide what to fix while the other members still run. Do not edit files
while a member is still reviewing the same checkout.

## Code review

Before an audit, address outstanding PR comments, fix known issues, and run the
relevant checks. Give council the updated implementation; do not defer known
fixes until reviews return. If the user wants to discard the implementation and
explore new ideas, skip fixes to code being replaced.

Ask each member for a score out of 10 with the findings behind it. Count each
full review pass as one round. A fresh review after fixes starts a new round.

If the work should change, make the fixes and request a fresh review. Continue
until every member scores 9/10 or better, or two straight rounds bring no
improvement. If a member stalls below the bar with consistent criticism, say
that plainly rather than rounding up.

## Hill climb

For answers, copy and plans, run the loop in two steps per round:

1. Every member answers the task independently, in parallel, seeing only the
   task.
2. Every member grades every answer blind — anonymised, its own answer
   excluded — out of 10.

Rewrite the leading answer from the criticisms collected across all grades, and
put the rewrite up for a blind re-grade next round. Stop under the same rule:
every member at 9/10, or two stalled rounds.

## Scores

If a member gives no score, write `no score`. Do not invent one. If a member
disagrees with the others, report the disagreement; do not average it away.

## Pull requests

If the work ends in a pull request, put the results in the PR description. Put
this section before the model and harness line at the end:

```markdown
## Council review

Rounds: 2

| Member | Round 1 | Round 2 |
| --- | --- | --- |
| GLM 5.3 Flash | 7/10 | 9/10 |
| DeepSeek V4.1 Flash | 8/10 | 10/10 |
| MiMo v2.6 Flash | 7/10 | 9/10 |
```

If the PR is open, edit the description. Do not post a comment for this. If
there is no PR, put the same results in the final reply only.

## Scope

Do not let repeated reviews result in scope creep. It is your job to fight to
keep scope limited.
