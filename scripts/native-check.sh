#!/usr/bin/env bash
# Dispatch and both PR runners execute this profile. The gate sources its
# own policy copy, never the proposal's version.
native_env=(env CI=true WN_TARGET=)
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  set -euo pipefail
  "${native_env[@]}" bash tests/pr-gate-test.sh
  exec "${native_env[@]}" bash scripts/build.sh test
fi

native_evidence() {
  printf 'Local-Checks: native-v1 base=%s tree=%s\n' "$1" "$2"
}

# 1: missing or ambiguous author assertions. 2: valid trailers but no proof
# of this profile on this exact revision, so CI must run the full build.
native_trailers() {
  local sha=$1 parents tree trailers
  parents=$(git show -s --format=%P "$sha") || return 1
  tree=$(git rev-parse "$sha^{tree}") || return 1
  trailers=$(git show -s --format=%B "$sha" | git interpret-trailers --parse) || return 1
  awk -F: -v expected="$(native_evidence "$parents" "$tree")" '
    tolower($1) == "local-checks" { checks++; if ($0 == expected) current = 1; if ($0 !~ /:[[:space:]]*[^[:space:]]/) bad = 1 }
    tolower($1) == "local-review" { reviews++; if ($0 !~ /:[[:space:]]*[^[:space:]]/) bad = 1 }
    END {
      if (checks != 1 || reviews != 1 || bad) exit 1
      if (!current) exit 2
    }
  ' <<<"$trailers" || return $?
  [[ $parents =~ ^[0-9a-f]{40}$ ]] || return 2
}
