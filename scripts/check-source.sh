#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

COMMENT_MAX="${WN_COMMENT_MAX:-10031}"
SLEEP_ALLOWED=(
  app/idle.odin
  app/geo.odin
  app/decoder_ipc.c
  app/helper_ipc.c
  app/ocarina.c
  app/stt.c
  app/tts.c
)

index_grep() {
  local status=0
  git grep --cached "$@" || status=$?
  [ "$status" -le 1 ] || exit "$status"
}

failed=0
sleeps="$(index_grep -nE '(time\.(accurate_)?sleep|thread\.yield|SDL_Delay|Delay|usleep|nanosleep)\(' -- \
  'app/*.odin' 'app/*.c' 'app/*.cpp' 'marmot/*.odin' "${SLEEP_ALLOWED[@]/#/:(exclude)}")"
if [ -n "$sleeps" ]; then
  printf '%s\n' "$sleeps" >&2
  cat >&2 <<'EOF'
✗ Sleeping hides a race or a missing signal. Fix the cause instead:
    worker waiting for jobs      sync.cond_wait, as in pic_worker (app/profiles.odin)
    worker with a result ready   frame_wake()
    waiting for a thread         thread.join
  Do not add the file to SLEEP_ALLOWED without the user's approval.
EOF
  failed=1
fi

comments="$(index_grep -hE '(^|[[:space:]])(//|/\*)|^[[:space:]]*\*[[:space:]]' -- \
  '*.odin' '*.c' '*.h' '*.cpp' '*.hpp' '*.rs' | wc -l)"
if [ "$comments" -gt "$COMMENT_MAX" ]; then
  cat >&2 <<EOF
✗ $((comments)) comment lines, limit $COMMENT_MAX. New code comments are banned.
  Delete the comment and say it with a name, type, assertion, test or lint error.
  If it excuses a workaround, fix the workaround.
  Do not raise COMMENT_MAX. If this comment is essential, delete a stale one.
EOF
  failed=1
elif [ "$comments" -lt "$COMMENT_MAX" ] && [ -z "${WN_COMMENT_MAX:-}" ]; then
  echo "check-source: $((comments)) comment lines; lower COMMENT_MAX in scripts/check-source.sh to match."
fi
exit "$failed"
