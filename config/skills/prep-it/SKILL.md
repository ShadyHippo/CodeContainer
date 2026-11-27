---
name: prep-it
description: Do send-it's work up to the commit — finish the change, prove it, review it with the council, then hand it back for the user's review. Nothing is committed, pushed, or filed. Trigger this if the user says "prep it", "prep-it", or asks for a change to be ready for their review.
---

# Prep It

`prep-it` is a subset of `send-it`: the same work, ending one step earlier. Do
the same work as [send-it](../send-it/SKILL.md), but stop before the commit and
push. The user reviews the change themselves. An explicit "prep it" request
authorizes that work without a separate "send it" request, including send-it's
testing permission. Its merge and PR permissions do not apply. The overrides
below take precedence.

## No committing

You may edit files, run tests, create fixtures, and use whatever the proof
needs. Never commit, push, stash, discard changes, or create branches. Leave
the change unstaged, so `git diff` shows all of it. The change lives in the
working tree, uncommitted, when you stop.

## Steps

Run send-it's steps 1 to 3, then stop:

1. **Finish the change.** send-it's smallest-change rule applies: fix the case
   that happened, not every case that could.
2. **Prove it.** send-it's proof rules apply in full. When you cannot find a
   way to prove a change, you do not have full confidence — ask the user, per
   send-it's asking rules.
3. **Get feedback.** Run the review through the `council` skill. Fix real
   findings and re-review under the council's stop rule. Every fix needs its
   own proof. Do not edit files while a member is reviewing the same checkout.

## Handoff

End with a report, not a commit:

- what changed, and the smallest-change decisions you made,
- the proof for every change, command by command,
- the council outcome — rounds, each member's final score, or the plateau,
- what you deliberately left out (scope, follow-ups),
- that nothing is committed or pushed.

If the user says "send it" next, the change is already finished, proven and
reviewed: send-it starts at step 4 after confirming the working tree still
holds the reviewed diff.
