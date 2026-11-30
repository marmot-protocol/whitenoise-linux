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
| `files`, `tier` | the session | owned paths, one per line; `0`, `1` or `2` |
| `worker.md`, `commit-msg` | the worker | what changed, what it ran, risks; subject and body |
| `review.md` | the reviewer | `Status: ACK` or `NAK` on the first line, findings, `Base:` of the reviewed base, `Tree:` of the reviewed index tree, a `Local-Review:` line |
| `check.log`, `commit`, `pr` | `dispatch.sh` | check output, the signed commit, the proposal id |

Tiers set how much of the diff you read: `0` docs, tests and formatting;
`1` app code outside `app/vault*.odin`, `app/vault_session.odin`, `marmot/`
and `app/workers.odin`; `2` everything else. `intake` refuses a tier 0 or 1
diff over 300 changed lines.

## Procedure

1. **Specs.** Draft each task's intent outside the ledger, in a scratch file:
   the request in the user's words, acceptance criteria, the files it may
   touch and its non-goals. A planner subagent can draft them from one line
   each. Show the user the list; nothing runs before the user accepts it.
2. **Claim and check out.** `scripts/dispatch.sh claim <task> <path>...` with
   spec's paths. A refused claim waits until the other task is `drop`ped.
   Only after `claim` succeeds do you write `intent.md` and `tier` into the
   ledger, so a refused task leaves nothing behind.
   Then, from the repository, `ovnfs new --name <task> --rev origin/master`.
   The checkout keeps the main checkout's staged `vendor/` and `build/`; when
   its `DEPS_PIN`, `patches/` or MDK tree differ from `origin/master`,
   `scripts/build.sh` stops with an MDK patch conflict. Wait for the two to
   converge, or stage a checkout at `origin/master` on a machine with room
   for a cold Cargo build and take task checkouts from that one.
3. **Workers.** One editing `task` subagent per checkout, all in one `tasks[]`
   batch. Each prompt names its checkout, its ledger directory and the ledger
   paths of nothing else. When the spec leaves room to interpret, use two
   planners and pick a plan before the worker edits: two workers in one
   checkout would mix their edits into one tree.
4. **Review.** One `reviewer` subagent per task, in one batch, on the diff
   against `intent.md`. A `NAK` goes back to a worker as a new task with the
   findings, then to a fresh review.
5. **Intake.** `scripts/dispatch.sh intake <task> <checkout>`. It runs
   `scripts/build.sh test` inside the Cargo resource budget, then commits. On
   a refusal, fix the cause and run it again; on a failed check, read
   `check.log`.
6. **PR page.** Follow `pr-description` for each task, one `task` subagent per
   page, and show the user every preview in one batch. After approval, render,
   then, from the task checkout (ngit discovers the repository from its
   working directory, and the seed does not have the signed object), rebase
   the task branch onto the current `origin/master` (ngit refuses a proposal
   behind the tip) and send the verified commit, not `HEAD`:
   `ngit send origin/master..pr/<task> --subject "$(head -n 1 "$dir/commit-msg")" --description "$(cat "$dir/body.md")" --force-pr --json`
   Do not pass `--base`: ngit 3.2.0 then rejects the proposal as not
   descended from that commit even when the ancestry holds.
   and record the id with `scripts/dispatch.sh sent <task> <pr-id>`.
7. **Inbox and cleanup.** `scripts/dispatch.sh inbox` lists every task with its
   state. After a merge, or to release a claim, `ovnfs rm <task>` and
   `scripts/dispatch.sh drop <task>`.

## Rules for every subagent prompt

- Work only inside your checkout and ledger directory, by absolute path. Other
  sessions edit the main checkout.
- Never commit, push, rebase, switch branches or stage. `intake` commits.
- Never kill a process you did not start. `pkill -f` matches other sessions'
  test runs; clean up by the PIDs of your own shell.
- Workers run focused checks only: `odin check app`, then
  `tests/odin.sh app -- -tests:<name>`. `intake` runs the whole suite once.
- Workers stop at the spec's files and non-goals, and write `worker.md` and
  `commit-msg` (imperative subject under 50 characters, a body that says what
  and why).
- Reviewers never edit. `review.md` opens with exactly `Status: ACK` or
  `Status: NAK`, and its `Local-Review:` line names the reviews in a few
  words, as in `Local-Review: Independent layout and timeline review`. Its
  `Base:` line is `git merge-base HEAD origin/master`, and its `Tree:` line
  is the reviewed index tree, so a verdict cannot cover another base or
  another tree. Review `git diff --no-renames <base>` plus the untracked
  files, and compute the tree without touching the real index:
  Publish the completed report under the same lock `dispatch.sh` uses, so a
  later verdict cannot land between intake's check and its commit:

  ```sh
  state=${XDG_STATE_HOME:-$HOME/.local/state}/whitenoise-linux/dispatch
  (
    exec 9>"$state/.lock"
    flock -x 9
    cp review.md "$state/<task>/review.md"
  )
  ```

  ```sh
  index=$(mktemp)
  GIT_INDEX_FILE=$index git read-tree HEAD
  GIT_INDEX_FILE=$index git add -A
  GIT_INDEX_FILE=$index git write-tree
  rm -f "$index"
  ```

## PR bodies

The checks and the reviews go in the commit trailers, not the PR body. The
body follows `pr-description` and `pr-no-verification-noise`.
