---
name: wn-dispatch
description: Run task specs through local workers, an independent reviewer and one signed, checked commit on a pr/ branch. Use when asked to dispatch, fan out or queue tasks, run many agents on this repo, or open PRs from agent work; also for the review inbox. Triggers - dispatch, fan out, parallel tasks, task queue, intake, inbox, worker, reviewer, Local-Checks, Local-Review.
---

# Dispatching agent work

```text
intent.md --> spec + claim --> ovnfs checkout --> worker --> reviewer --> intake --> PR page --> ngit send
 your line     scripts/        one per task      edits      review.md   check, sign  pr-description  pr id
               dispatch.sh
```

`scripts/dispatch.sh` owns everything that must be mechanical: exclusive file
claims, the check, the signed commit and its `Local-Checks` and `Local-Review`
trailers, and the ledger. The session owns the agents around it: specs,
workers, reviewers, rework, PR pages and `ngit send`.

## Ledger

`$XDG_STATE_HOME/whitenoise-linux/dispatch/<task>/` (default
`~/.local/state/whitenoise-linux/dispatch`). A task name is `[a-z0-9-]` and
becomes the branch `pr/<task>`.

| File | Written by | Holds |
| --- | --- | --- |
| `intent.md` | you or the planner | the request, acceptance criteria, files, non-goals |
