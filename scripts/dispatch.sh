#!/usr/bin/env bash
# Local task ledger. Each task owns one directory under
# $XDG_STATE_HOME/whitenoise-linux/dispatch. `intake` is the only step that
# turns a task into a commit, and it refuses an unreviewed tree, a path
# outside the claim, a checkout with commits of its own, a diff over budget,
# a failed check, a drifted tree or an unsigned commit.
# .agents/skills/wn-dispatch/SKILL.md drives the agents around it.
#
#   intent.md    the request and its spec          commit-msg  subject and body
#   files        owned paths, one per line          review.md   the reviewer's verdict
#   tier         0, 1 or 2                          check.log   output of the check
#   worker.md    what the worker did and ran        commit      the signed commit
#   pr           proposal id, after `ngit send`
#
# review.md opens with exactly `Status: ACK`, `Base: <commit> of the base it
# reviewed and `Tree: <git tree id> of the reviewed index tree, so a verdict
# cannot cover a different base or different bytes. Reviewers compute that
# tree without touching the real index:
#   index=$(mktemp)
#   GIT_INDEX_FILE=$index git read-tree HEAD
#   GIT_INDEX_FILE=$index git add -A
#   GIT_INDEX_FILE=$index git write-tree
#   rm -f "$index"
set -euo pipefail

STATE="${XDG_STATE_HOME:-$HOME/.local/state}/whitenoise-linux/dispatch"
BASE=origin/master
# Lines a tier 0 or 1 task may add or delete. A larger diff goes back for splitting.
DIFF_BUDGET=300
RESERVE_KIB=$((8 * 1024 * 1024))

usage() {
  echo "Usage: scripts/dispatch.sh claim <task> <path>... | intake <task> <worktree> | sent <task> <pr-id> | drop <task> | inbox" >&2
  exit 1
}
die() { echo "dispatch: $*" >&2; exit 1; }

valid_task() {
  case "$1" in '' | *[!a-z0-9-]*) die "task names are [a-z0-9-]+: $1" ;; esac
}

# Claims are repository-relative paths. Normalize them before storing, so the
# prefix comparisons cannot disagree about `docs/` or `./docs`.
canonical() {
  local p=$1
  case "$p" in '' | /* | .. | ../* | */.. | */../* | */. | */./* | ./* | . | */.git | */.git/* | .git | .git/* | *//*) die "claim path is not repository-relative: $p" ;; esac
  case "$p" in *$'\n'* | *$'\r'*) die "claim paths must be one line: $p" ;; esac
  while [ "$p" != "${p%/}" ]; do p="${p%/}"; done
  [ -n "$p" ] || die "claim path is empty after normalization"
  printf '%s\n' "$p"
}

# Two paths collide when one is the other or lies beneath it.
collides() {
  case "/$1/" in "/$2/"*) return 0 ;; esac
  case "/$2/" in "/$1/"*) return 0 ;; esac
  return 1
}

# A changed path is owned when it is a claimed path or lies beneath one.
owned() {
  local claimed
  while IFS= read -r claimed; do
    [ -n "$claimed" ] || continue
    case "/$1/" in "/$claimed/"*) return 0 ;; esac
  done <"$2"
  return 1
}

# scripts/build.sh runs Cargo. Give it 80% of the CPUs and the memory above an
# 8 GiB reserve, the budget ci-container.sh enforces on CI runners, and stop
# the scope if anything else eats the reserve.
limited() {
  local cpus quota available unit="wn-dispatch-${task}.scope"
  cpus=$(getconf _NPROCESSORS_ONLN)
  quota=$((cpus * 80))
  [ "$quota" -le 640 ] || quota=640
  available=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
  ((available > RESERVE_KIB + 512 * 1024)) || die "cannot keep an 8 GiB RAM reserve"
  (
    # Wait for the scope to exist before watching, or an early breach is lost.
    until systemctl --user show "$unit" >/dev/null 2>&1; do sleep 0.1; done
    while (( $(awk '/^MemAvailable:/ {print $2}' /proc/meminfo) >= RESERVE_KIB )); do sleep 1; done
    echo 'Stopping the check to preserve 8 GiB of available RAM.' >&2
    : >"$dir/.breach"
    systemctl --user stop "$unit" || true
  ) &
  guard_pid=$!
  trap '[ -n "${guard_pid:-}" ] && kill "$guard_pid" 2>/dev/null || true' EXIT
  # WN_TARGET would turn even `test` into a cross package, not a native suite.
  # The scope can start before the monitor samples memory, so check here too.
  env WN_TARGET= systemd-run --user --scope --quiet --unit "$unit" \
    -p "CPUQuota=${quota}%" -p "MemoryMax=$((available - RESERVE_KIB - 512 * 1024))K" \
    bash -c '
      read -r _ available _ < <(grep -m1 "^MemAvailable:" /proc/meminfo)
      if (( available < $1 )); then : >"$2"; exit 1; fi
      shift 2
      exec "$@"
    ' _ "$RESERVE_KIB" "$dir/.breach" "$@"
}

claim() {
  local task=$1 path dir other
  shift
  mkdir -p "$STATE"
  # Two claims must not both see an empty slot, so hold the lock from the
  # collision scan to the write. flock is util-linux, so this is Linux-only.
  exec 9>"$STATE/.lock"
  flock -x 9
  [ ! -e "$STATE/$task/commit" ] || die "$task is already committed"
  local claimed=()
  for path in "$@"; do
    path=$(canonical "$path")
    for dir in "$STATE"/*/files; do
      [ "$dir" != "$STATE/$task/files" ] && [ -e "$dir" ] || continue
      while IFS= read -r other; do
        if collides "$path" "$other"; then die "$path is claimed by ${dir#"$STATE"/}"; fi
      done <"$dir"
    done
    claimed+=("$path")
  done
  mkdir -p "$STATE/$task"
  printf '%s\n' "${claimed[@]}" >"$STATE/$task/files"
}

intake() {
  local task=$1 worktree=$2 dir="$STATE/$1" start=$SECONDS path base candidate tree lines guard_pid snapshot
  cd "$worktree"
  [ -z "$(git symbolic-ref -q HEAD)" ] || die "$task: intake works on a detached HEAD"
  # The claim must stay valid through publication: a later claim or drop
  # waits for this intake to finish.
  exec 9>"$STATE/.lock"
  flock -x 9
  [ ! -e "$dir/commit" ] || die "$task is already committed"
  git show-ref --verify --quiet "refs/heads/pr/$task" && die "$task: pr/$task already exists"
  # The verdict, hashes and review trailer all come from one snapshot, so a
  # later report cannot mix an old ACK with a new NAK.
  [ -f "$dir/review.md" ] || die "$task has no review.md"
  snapshot=$(cat "$dir/review.md")
  # The verdict is the exact first line, and it covers one tree.
  [ "$(head -n 1 <<<"$snapshot")" = 'Status: ACK' ] || die "$task needs 'Status: ACK' on the first line of review.md"
  grep -q '^Tree: [0-9a-f]\{40\}$' <<<"$snapshot" || die "review.md needs 'Tree: <40 hex>' of the reviewed index tree"
  grep -q '^Base: [0-9a-f]\{40\}$' <<<"$snapshot" || die "review.md needs 'Base: <40 hex>' of the reviewed base"
  grep -q '^Local-Review: .\+' <<<"$snapshot" || die "review.md needs a 'Local-Review: <reviews>' line"
  [ -s "$dir/files" ] || die "$task claims no files"
  [ -s "$dir/commit-msg" ] || die "$task has no commit-msg"
  base=$(git merge-base HEAD "$BASE")
  [ "$base" = "$(git rev-parse HEAD)" ] || die "$task: the checkout has commits that are not on $BASE"
  [ "$(grep -m1 '^Base: ' <<<"$snapshot")" = "Base: $base" ] || die "$task: review.md covers a different base"
  # Stage everything, then let the hook format before the review binding and
  # the path and size checks, so it cannot stage an unclaimed file later.
  git add -A
  candidate=$(git write-tree)
  [ "$(grep -m1 '^Tree: ' <<<"$snapshot")" = "Tree: $candidate" ] || die "$task: review.md covers a different tree"
  bash .githooks/pre-commit
  tree=$(git write-tree)
  [ "$tree" = "$candidate" ] || die "$task: the hook changed the candidate; re-review the formatted tree"
  while IFS= read -r -d '' path; do
    owned "$path" "$dir/files" || die "$path is outside the claim in $task/files"
  done < <(git diff --cached --no-renames --name-only -z "$base")
  lines=$(git diff --cached --no-renames --numstat -z "$base" | awk -v RS='\0' -F'\t' '$1 != "-" {t += $1 + $2} END {print t + 0}')
  if ((lines > DIFF_BUDGET)) && [ "$(cat "$dir/tier" 2>/dev/null)" != 2 ]; then
    die "$task changes $lines lines; split it or mark it tier 2"
  fi
  echo "==> $task: scripts/build.sh test"
  rm -f "$dir/.breach"
  if ! limited bash scripts/build.sh test >"$dir/check.log" 2>&1; then
    tail -n 40 "$dir/check.log" >&2
    die "$task failed scripts/build.sh test; log in $dir/check.log"
  fi
  kill "$guard_pid" 2>/dev/null || true
  wait "$guard_pid" 2>/dev/null || true
  trap - EXIT
  [ ! -e "$dir/.breach" ] || die "$task: the 8 GiB reserve was breached"
  # The committed bytes are the reviewed bytes, or there is no commit.
  [ "$(git write-tree)" = "$candidate" ] || die "$task: the check changed the tree"
  git -c status.renames=false status --porcelain -z --untracked-files=all |
    awk -v RS='\0' 'substr($0, 2, 1) != " " {bad = 1} END {exit bad}' ||
    die "$task: the check left unstaged or untracked files"
  {
    cat "$dir/commit-msg"
    printf '\nLocal-Checks: scripts/build.sh test (%ss, exit 0)\n' "$((SECONDS - start))"
    grep -m1 '^Local-Review: .\+' <<<"$snapshot"
  } >"$dir/commit-msg.final"
  # commit-tree takes the checked tree, base and message verbatim: no second
  # hook run, no message rewriting, and nothing on HEAD until it is verified.
  commit=$(git commit-tree -S -p "$base" "$candidate" <"$dir/commit-msg.final")
  [ "$(git cat-file commit "$commit" | sed -n '1s/^tree //p')" = "$candidate" ] || die "$task: the commit has a different tree"
  [ "$(git cat-file commit "$commit" | sed -n '2s/^parent //p')" = "$base" ] || die "$task: the commit has a different parent"
  git cat-file commit "$commit" | sed '1,/^$/d' | git interpret-trailers --parse | awk -F: '
    tolower($1) == "local-checks" { checks++; if ($0 !~ /:[[:space:]]*[^[:space:]]/) bad = 1 }
    tolower($1) == "local-review" { reviews++; if ($0 !~ /:[[:space:]]*[^[:space:]]/) bad = 1 }
    END { exit !(checks == 1 && reviews == 1 && !bad) }
  ' || die "$task: the commit does not satisfy the trailer gate"
  git verify-commit "$commit" >/dev/null 2>&1 || die "$task: the candidate is not signed"
  git branch "pr/$task" "$commit"
  printf '%s\n' "$commit" >"$dir/commit"
  echo "==> $task: committed $(git rev-parse --short "$commit") on pr/$task"
}

inbox() {
  local dir task state
  printf '%-30s %4s  %-9s %s\n' TASK TIER STATE PR
  for dir in "$STATE"/*/; do
    [ -d "$dir" ] || continue
    task=${dir#"$STATE"/}
    task=${task%/}
    if [ -e "$dir/pr" ]; then state=sent
    elif [ -e "$dir/commit" ]; then state=committed
    elif [ ! -e "$dir/files" ]; then state=new
    elif [ "$(head -n 1 "$dir/review.md" 2>/dev/null)" = 'Status: ACK' ]; then state=reviewed
    elif [ -e "$dir/worker.md" ]; then state=worked
    else state=claimed; fi
    printf '%-30s %4s  %-9s %s\n' "$task" "$(cat "$dir/tier" 2>/dev/null)" "$state" "$(cat "$dir/pr" 2>/dev/null)"
  done
}

case "${1:-}" in
  claim) [ $# -ge 3 ] || usage; valid_task "$2"; claim "${@:2}" ;;
  intake) [ $# == 3 ] || usage; valid_task "$2"; intake "${@:2}" ;;
  sent) [ $# == 3 ] || usage; valid_task "$2"; mkdir -p "$STATE/$2"; printf '%s\n' "$3" >"$STATE/$2/pr" ;;
  drop) [ $# == 2 ] || usage; valid_task "$2"; mkdir -p "$STATE"; exec 9>"$STATE/.lock"; flock -x 9; rm -rf "$STATE/$2" ;;
  inbox) inbox ;;
  *) usage ;;
esac
