#!/usr/bin/env bash
# Assemble package-private tests outside the production source tree.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
usage() {
  echo "Usage: tests/odin.sh app [compiler flags [-- runner args] | --isolated]" >&2
  echo "       tests/odin.sh app/sdlrl [compiler flags [-- runner args]]" >&2
  echo "       tests/odin.sh nes-decoder [compiler flags [-- runner args]]" >&2
  exit 1
}
package="${1:-}"
case "$package" in
app | app/sdlrl | nes-decoder) ;;
*) usage ;;
esac
shift
all=false
focused=()
flags=()
runner=false
for arg in "$@"; do
  case "$arg" in
    --isolated) [[ $package == app && $# == 1 ]] || usage; all=true; continue ;;
    --) $runner && usage; runner=true; continue ;;
    -define:ODIN_TEST_NAMES=*) $runner && usage; names=${arg#*=}; names=${names%,} ;;
    -tests:*) $runner || usage; names=${arg#*:} ;;
    *) $runner && usage; flags+=("$arg"); continue ;;
  esac
  [[ $names =~ ^[[:alnum:]_.]+(,[[:alnum:]_.]+)*$ ]] || usage
  IFS=, read -ra selectors <<<"$names"
  for name in "${selectors[@]}"; do
    if [[ $package == app/sdlrl ]]; then name=${name#sdlrl.}; else name=${name#main.}; fi
    [[ $name =~ ^[[:alnum:]_]+$ ]] || usage
    [[ " ${focused[*]} " != *" $name "* ]] || usage
    focused+=("$name")
  done
done
if $runner && ((${#focused[@]} == 0)); then usage; fi
set -- "${flags[@]}" -define:ODIN_TEST_LOG_STATE_CHANGES=true -define:ODIN_TEST_FANCY=false
export SDL_VIDEODRIVER="${SDL_VIDEODRIVER:-dummy}"
# build.sh already wrote this input, and compilers may be reading it now.
if [ -z "${WN_ODIN_TEST_BUILD_KEY:-}" ]; then bash "$HERE/scripts/observability.sh"; fi

if [ -d "$HERE/build/odin-root" ]; then
  export ODIN_ROOT="$HERE/build/odin-root"
fi
LINK_ARGS=()
TEST_COMMAND=()
case "$(uname -s)" in
OpenBSD)
  LINK_ARGS=('-extra-linker-flags:-Wl,--wrap=execve,--exclude-libs=libmarmot_c.a')
  ;;
Linux)
  LINK_ARGS=('-extra-linker-flags:-Wl,--exclude-libs=libmarmot_c.a')
  # LLD links the test executable in about 1.2 s where GNU ld takes 11.0 s.
  # Odin splits ODIN_CLANG_PATH into a command and its arguments, so ask that
  # Clang unquoted. A caller's -linker flag, or a value with quotes that the
  # probe cannot split, keeps the default linker. Globbing is off, so a
  # wildcard in the value is passed to Clang exactly as Odin passes it.
  clang=${ODIN_CLANG_PATH:-clang}
  case " $* " in *-linker[:=]*) clang='' ;; esac
  # A quote or a carriage return is not split here the way Odin splits it.
  case $clang in *'"'* | *$'\r'*) clang='' ;; esac
  lld=''
  # shellcheck disable=SC2086
  [ -n "$clang" ] && lld="$(set -f; $clang -print-prog-name=ld.lld 2>/dev/null || true)"
  if [ -x "$lld" ]; then LINK_ARGS=(-linker:lld "${LINK_ARGS[@]}"); fi
  case " $* " in *-use-single-module* | *-use-separate-modules*) ;; *)
    LINK_ARGS=(-use-separate-modules "${LINK_ARGS[@]}")
    ;;
  esac
  if [ "${CI:-}" = true ]; then
    # A crashed Odin test can leave a mutex locked in the test runner.
    TEST_COMMAND=(timeout --verbose --kill-after=5s 2m)
  fi
  ;;
esac

# Every isolated test gets a fresh process; WN_BUILD_JOBS of them run at once.
# Background jobs ignore SIGINT, so an interrupt must reach their tests. A
# live job's test gets TERM, then KILL after a grace period, and every job is
# reaped before the logs go. Only PIDs the shell still lists as running are
# signalled, so a finished job's reused PID is never hit.
halt() {
  local pid deadline=$((SECONDS + 10))
  trap '' INT TERM HUP
  while [ -n "$(jobs -rp)" ] && [ "$SECONDS" -lt "$deadline" ]; do
    for pid in $(jobs -rp); do pkill -TERM -P "$pid" 2>/dev/null || true; done
    sleep 0.2
  done
  for pid in $(jobs -rp); do
    pkill -KILL -P "$pid" 2>/dev/null || true
    kill -KILL "$pid" 2>/dev/null || true
  done
  wait
  exit $((128 + $(kill -l "$1")))
}

# Every isolated test gets a fresh process; WN_BUILD_JOBS of them run at once.
# Each writes its own log, so the summary keeps the declared order and a
# failed test prints its output after the passes.
run_isolated() {
  local check="$1"
  # An outer timeout can signal the whole group. This worker ignores that so
  # it stays alive to cancel and reap its test, which gets the default back.
  trap '' TERM HUP
  if (trap - TERM HUP; export SDL_VIDEODRIVER=dummy; exec "${TEST_COMMAND[@]}" "$fixture/test" "-tests:$check") >"$log_dir/$check.log" 2>&1 &&
     awk -v want="$check" -v expected=isolated -f "$HERE/tests/odin-report.awk" "$log_dir/$check.log" >"$log_dir/$check.row" 2>"$log_dir/$check.err"; then
    touch "$log_dir/$check.passed"
  fi
}

run_tests() {
  local jobs="${WN_BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}" check failed=() isolated=()
  [ "$jobs" -ge 1 ] 2>/dev/null || jobs=1
  # Two tests capture to the one path WN_FOLDER_CAPTURE names; keep their order.
  [ -z "${WN_FOLDER_CAPTURE:-}" ] || jobs=1
  if ((${#focused[@]})); then
    for check in "${focused[@]}"; do
      if ! "${TEST_COMMAND[@]}" "$fixture/test" "-tests:$check" 2>&1 |
          awk -v want="$check" -f "$HERE/tests/odin-report.awk" >>"$manifest"; then
        failed+=("$check")
      fi
    done
    cat "$manifest"
    ((${#failed[@]} == 0))
    return
  fi
  local shared="$log_dir/shared.tsv"
  if ! "${TEST_COMMAND[@]}" "$fixture/test" 2>&1 |
      awk -f "$HERE/tests/odin-report.awk" >"$shared"; then
    sort "$shared" >"$manifest"
    return 1
  fi
  if ! awk '$2=="shared" && $3=="passed" {n++} END {exit !n}' "$shared"; then
    sort "$shared" >"$manifest"
    echo 'No shared tests executed' >&2
    return 1
  fi
  if ! $all; then
    sort "$shared" >"$manifest"
    awk '{n[$2 " " $3]++} END {for (k in n) print n[k], k}' "$manifest"
    return 0
  fi
  awk '$2=="isolated" && $3=="skipped" {print $1}' "$shared" | sort >"$log_dir/queue"
  mapfile -t isolated <"$log_dir/queue"
  if ((${#isolated[@]} == 0)); then
    sort "$shared" >"$manifest"
    echo 'No isolated tests discovered' >&2
    return 1
  fi
  trap 'halt INT' INT
  trap 'halt TERM' TERM
  trap 'halt HUP' HUP
  for check in "${isolated[@]}"; do
    while [ "$(jobs -rp | wc -l)" -ge "$jobs" ]; do wait -n || true; done
    run_isolated "$check" &
  done
  wait
  trap - INT TERM HUP
  awk '$2!="isolated" || $3!="skipped"' "$shared" >"$log_dir/results"
  for check in "${isolated[@]}"; do
    if [ -e "$log_dir/$check.passed" ]; then
      cat "$log_dir/$check.row" >>"$log_dir/results"
    else
      failed+=("$check")
      printf '%s\tisolated\tfailed\n' "$check" >>"$log_dir/results"
      echo "==> $check failed"
      cat "$log_dir/$check.log"
      if [ -f "$log_dir/$check.err" ]; then cat "$log_dir/$check.err"; fi
    fi
  done
  sort "$log_dir/results" >"$manifest"
  awk '{n[$2 " " $3]++} END {for (k in n) print n[k], k}' "$manifest"
  [ "${#failed[@]}" -eq 0 ]
}

mkdir -p "$HERE/build"
# The uncached fixture and the isolated-test logs are removed on exit.
scratch=()
cleanup() {
  local dir
  for dir in "${scratch[@]}"; do rm -rf "$dir"; done
}
trap cleanup EXIT
log_dir="$(mktemp -d "$HERE/build/odin-test.XXXXXX")"
scratch+=("$log_dir")
report="${WN_TEST_MANIFEST:-$HERE/build/odin-${package//\//-}.tsv}"
manifest="$log_dir/manifest"
echo "==> Test manifest: $report"
: >"$manifest"
trap 'if mv -f "$manifest" "$report"; then cleanup; else cleanup; exit 1; fi' EXIT
awk '
  /ODIN_TEST_NAMES|WN_PERF/ {
    print FILENAME ":" FNR ": use test_isolated() instead of compile-time selection"
    bad = 1
  }
  FILENAME !~ /\/client_test[.]odin$/ && /marmot[.]client_new/ {
    print FILENAME ":" FNR ": use temp_test_client or test_client_open for headless tests"
    bad = 1
  }
  END {exit bad}
' "$HERE"/tests/app/*.odin >&2
awk '
  FNR == 1 { joined = 0 }
  { sub("//.*", "") }
  !NF { next }
  /(&&|[|][|]|[?:])[[:space:](!]*nendo[.](box|virtual_rows)[(]/ || (joined && /^[[:space:](!]*nendo[.](box|virtual_rows)[(]/) {
    print FILENAME ":" FNR ": nest this in its own if; its deferred close runs even when the condition skips it"
    bad = 1
  }
  { joined = /(&&|[|][|]|[?])[[:space:](!]*$/ }
  END {exit bad}
' "$HERE"/app/*.odin >&2
if [ -n "${WN_ODIN_TEST_BUILD_KEY:-}" ]; then
  source "$HERE/scripts/build-cache.sh"
  printf -v flags '%q ' "$package" "${LINK_ARGS[@]}" "$@"
  key="$(build_cache_key "$WN_ODIN_TEST_BUILD_KEY $flags")"
  variant="$(build_cache_key "$flags")"
  fixture="$HERE/build/odin-test-cache/$variant"
  if build_cache_fresh "$key" "$fixture/stamp" "$fixture/test"; then
    echo "==> native test cache hit: $package $*"
    if [ -n "${WN_ODIN_TEST_BUILD_ONLY:-}" ]; then exit 0; fi
    run_tests
    exit 0
  fi
  rm -rf "$fixture"
  mkdir -p "$fixture"
else
  fixture="$(mktemp -d "$HERE/build/odin-test.XXXXXX")"
  scratch+=("$fixture")
fi
if [[ $package == nes-decoder ]]; then
  cp -a "$HERE/nes-decoder" "$fixture/nes-decoder"
  cp -a "$HERE/tests/nes-decoder/." "$fixture/nes-decoder/"
  ln -s "$HERE/build" "$fixture/build"
else
  cp -a "$HERE/app" "$fixture/app"
  cp -a "$HERE/tests/app/." "$fixture/app/"
  # Internal tests share the source file's private symbols.
  for module in nevent profiles vault_gate vault_pw tick grouphero video geo; do
    sed '/^package main$/d' "$fixture/app/${module}_internal_test.odin" >>"$fixture/app/$module.odin"
    rm "$fixture/app/${module}_internal_test.odin"
  done
  # Mobile onboarding exercises the gate's file-private layout too. Reuse its
  # production imports while retaining the test's sync/testing imports.
  sed '/^package main$/d; /import "base:runtime"/d; /import "core:os"/d; /import "nendo"/d; /import rl /d' "$fixture/app/mobile_onboard_test.odin" >>"$fixture/app/vault_gate.odin"
  rm "$fixture/app/mobile_onboard_test.odin"
  for entry in vendor marmot themes lang build; do
    ln -s "$HERE/$entry" "$fixture/$entry"
  done
  for helper in wn-archive wn-pdf wn-mesh wn-fbx wn-math wn-font wn-image; do
    ln -s "$HERE/build/$helper" "$fixture/$helper"
  done
  if [ "$(uname -s)" = Linux ]; then ln -s "$HERE/build/wn-ocarina" "$fixture/wn-ocarina"; fi
fi
odin build "$fixture/$package" -build-mode:test -out:"$fixture/test" "${LINK_ARGS[@]}" "$@"
# The stamp covers the executable, not its results: a hit still runs every test.
if [ -n "${WN_ODIN_TEST_BUILD_KEY:-}" ]; then
  build_cache_store "$key" "$fixture/stamp" "$fixture/test"
fi
if [ -n "${WN_ODIN_TEST_BUILD_ONLY:-}" ]; then exit 0; fi
run_tests
