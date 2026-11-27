---
name: prep-it
description: Prepare a change to CodeContainer for the user's review — verify it and review it with the council, then stop before the commit, build, push, publish or redeploy. Trigger this if the user says "prep it", "prep-it", or asks for release prep without shipping.
---

# Prep it

`prep-it` is a subset of `send-it`: the same preparation, ending one step
before the commit. Do the same work as [send-it](../send-it/SKILL.md), but stop
after the council review. The user reviews the change themselves; nothing is
committed, built, pushed, published or redeployed.

## No shipping

Never commit, push, stash, discard changes, create branches, or run `ship`.
Leave the change unstaged so `git diff` shows all of it. The change lives in
the working tree, uncommitted, when you stop.

## Steps

Run send-it's steps 0 to 2, then stop:

- **Preconditions.** You are in the project repo, the change is finished, and
  `gh auth status` and `git remote -v` check out.
- **Verify the change.** send-it's step 1 in full: re-read the actual diff,
  check for secrets and debug leftovers, run the repo's own checks, exercise
  behaviour changes. If you cannot verify it, say so and stop — "I think this
  is right" is a failure report, not a green light.
- **Council review.** Run the `council` skill on the diff. Fix real findings,
  each with its own proof, and re-review under the council's stop rule. Do not
  edit files while a member is reviewing the same checkout. A plateau with no
  open findings is an honest result — report it, do not round it up.

## Handoff

End with a report, not a release:

- what changed, and the smallest-change decisions you made,
- the proof for every change, command by command,
- the council outcome — rounds, each member's final score, or the plateau,
- what you deliberately left out (scope, follow-ups),
- that nothing is committed, built or deployed.

If the user says "send it" next, the change is already verified and
council-reviewed: send-it starts at step 3 after confirming the working tree
still holds the reviewed diff.
