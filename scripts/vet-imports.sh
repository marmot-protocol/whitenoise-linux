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
[ -d vendor/crop-circles ] && [ -f vendor/common-passwords.txt ] || exit 0
if [ -z "${ODIN_ROOT:-}" ] && [ -d build/odin-root ]; then
  export ODIN_ROOT="$PWD/build/odin-root"
fi

out="$(odin check app -vet-unused-imports -max-error-count:5000 2>&1)" && exit 0
printf '%s\n' "$out" >&2
exit 1
