#!/usr/bin/env bash
# Exercise the pinned compiler's actual success, failure and empty-selection logs.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "$here/../build/odin-report.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cp "$here/app/isolated_test.odin" "$tmp/"
cat >"$tmp/cases.odin" <<'ODIN'
package main
import "core:testing"

@(test)
ordinary :: proc(t: ^testing.T) {
	testing.expect(t, test_available(true) && !test_focused())
}

@(test)
restricted :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	testing.expect(t, false, "intentional failure after isolation")
}

@(test)
unsupported :: proc(t: ^testing.T) {
	if !test_available(false) {return}
	testing.fail(t)
}
ODIN
odin build "$tmp" -build-mode:test -out:"$tmp/run" -define:ODIN_TEST_LOG_STATE_CHANGES=true -define:ODIN_TEST_FANCY=false
parse() {
  awk -v want="$1" -f "$here/odin-report.awk" "$tmp/log" >"$tmp/rows" 2>"$tmp/errors"
}
trap 'cat "$tmp/log" "$tmp/rows" "$tmp/errors" >&2' ERR
"$tmp/run" >"$tmp/log" 2>&1
parse ''
grep -Fxq $'ordinary\tshared\tpassed' "$tmp/rows"
grep -Fxq $'restricted\tisolated\tskipped' "$tmp/rows"
grep -Fxq $'unsupported\tshared\tunavailable' "$tmp/rows"
for name in missing restricted unsupported; do
  "$tmp/run" "-tests:$name" >"$tmp/log" 2>&1 || [[ $name == restricted ]]
  if parse "$name"; then echo "Accepted $name as a pass" >&2; exit 1; fi
  case $name in
    missing) grep -Fxq $'missing\tunknown\tnot-run' "$tmp/rows" ;;
    restricted) grep -Fxq $'restricted\tisolated\tfailed' "$tmp/rows" ;;
    unsupported) grep -Fxq $'unsupported\tshared\tunavailable' "$tmp/rows" ;;
  esac
done
: >"$tmp/log"
if parse ''; then echo 'Accepted empty discovery' >&2; exit 1; fi
