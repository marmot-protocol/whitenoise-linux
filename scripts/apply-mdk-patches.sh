#!/usr/bin/env bash
set -euo pipefail
MDK="$1"
shift
MDK_PATCHES=("$@")

# Compare whole prefixes: later patches can alter earlier reverse-check context.
mdk_applied_prefix() (
  index="$(mktemp "$MDK/.wn-index.XXXXXX")"
  trap 'rm -f "$index" "$index.paths"' EXIT
  export GIT_INDEX_FILE="$index"
  git -C "$MDK" read-tree HEAD || return 1
  paths=()
  for patch in "${MDK_PATCHES[@]}"; do
    git -C "$MDK" apply --cached "$patch" || return 1
    # Keep each prefix's paths, including files a later patch restores to HEAD.
    git -C "$MDK" diff --cached --name-only --no-renames -z HEAD >"$index.paths" || return 1
    while IFS= read -r -d '' path; do
      paths+=("$path")
    done <"$index.paths"
  done

  remaining="${#MDK_PATCHES[@]}"
  if [ "${#paths[@]}" -eq 0 ]; then
    printf '%s\n' "$remaining"
    return
  fi
  while ! git --literal-pathspecs -C "$MDK" diff --quiet --no-ext-diff -- "${paths[@]}"; do
    if [ "$remaining" -eq 0 ]; then
      return 1
    fi
    remaining=$((remaining - 1))
    git -C "$MDK" apply --cached --reverse "${MDK_PATCHES[remaining]}" || return 1
  done
  printf '%s\n' "$remaining"
)

# One diff of HEAD with every patch applied, built without touching the tree.
mdk_combined_patch() (
  index="$(mktemp "$MDK/.wn-index.XXXXXX")"
  trap 'rm -f "$index"' EXIT
  export GIT_INDEX_FILE="$index"
  git -C "$MDK" read-tree HEAD
  for patch in "${MDK_PATCHES[@]}"; do
    git -C "$MDK" apply --cached "$patch" || exit 1
  done
  git -C "$MDK" diff --cached --binary --no-ext-diff --no-renames --no-color HEAD
)

# The record of what this script applied lets another branch's patch set
# replace it. It is kept per HEAD, so a pin change never undoes upstream code.
record="$(git -C "$MDK" rev-parse --absolute-git-dir)/wn-applied-$(git -C "$MDK" rev-parse HEAD).patch"
combined="$(mktemp)"
trap 'rm -f "$combined"' EXIT
if ! mdk_combined_patch >"$combined"; then
  echo "==> The MDK patches do not apply to the pinned MDK commit" >&2
  exit 1
fi

if [ -s "$record" ] && ! cmp -s "$record" "$combined" &&
  git -C "$MDK" apply --reverse --check "$record" 2>/dev/null; then
  git -C "$MDK" apply --reverse "$record"
  if ! git -C "$MDK" apply --check "$combined"; then
    git -C "$MDK" apply "$record"
    echo "==> Local edits in $MDK conflict with this branch's patches" >&2
    exit 1
  fi
  git -C "$MDK" apply "$combined"
  cp "$combined" "$record"
  echo "==> Replaced another branch's MDK patches in $MDK"
  exit 0
fi

applied="$(mdk_applied_prefix)" || applied=0
for patch in "${MDK_PATCHES[@]:applied}"; do
  if git -C "$MDK" apply --check "$patch" 2>/dev/null; then
    git -C "$MDK" apply "$patch"
  elif ! git -C "$MDK" apply --reverse --check "$patch" 2>/dev/null; then
    echo "==> Patch conflicts with $MDK: $patch" >&2
    exit 1
  fi
done
cp "$combined" "$record"
