#!/usr/bin/env bash
# Odin does not warn on an unused import, so copy-pasted import headers
# accumulate. This is the check; callers decide the severity: a warning
# locally (scripts/build.sh, just dev, the pre-commit hook), fatal in CI.
#
# Exits 1 when app/ has an unused import (or any other check error), 0 when
# clean or when the toolchain/vendored packages are not there yet.
set -uo pipefail
cd "$(dirname "$0")/.."

command -v odin >/dev/null 2>&1 || exit 0
stage_root="$PWD"
if [ ! -f "$PWD/vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a" ] || [ ! -f "$PWD/vendor/common-passwords.txt" ]; then
  common_git="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  if [ -n "$common_git" ] && [ -f "${common_git%/.git}/vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a" ] && [ -f "${common_git%/.git}/vendor/common-passwords.txt" ]; then
    stage_root="${common_git%/.git}"
  else
    exit 0
  fi
fi
if [ -z "${ODIN_ROOT:-}" ] && [ -d "$stage_root/build/odin-root" ]; then
  export ODIN_ROOT="$stage_root/build/odin-root"
fi

if [ "$stage_root" = "$PWD" ]; then
  out="$(odin check app -vet-unused-imports -max-error-count:5000 2>&1)" && exit 0
else
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  cp -a "$PWD/app" "$tmp/app"
  cp -a "$PWD/marmot" "$tmp/marmot"
  for d in themes lang; do ln -s "$PWD/$d" "$tmp/$d"; done
  for d in vendor build; do ln -s "$stage_root/$d" "$tmp/$d"; done
  out="$(odin check "$tmp/app" -vet-unused-imports -max-error-count:5000 2>&1)" && exit 0
fi
printf '%s\n' "$out" >&2
exit 1
