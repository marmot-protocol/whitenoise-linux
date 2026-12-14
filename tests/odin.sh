#!/usr/bin/env bash
# Assemble package-private tests outside the production source tree.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
usage() {
  echo "Usage: tests/odin.sh app [compiler flags [-- runner args] | --isolated]" >&2
  echo "       tests/odin.sh app/sdlrl [compiler flags [-- runner args]]" >&2
  exit 1
}
package="${1:-}"
case "$package" in
app | app/sdlrl) ;;
*) usage ;;
esac
shift
isolated=()
runner_args=()
if [ "${1:-}" = --isolated ]; then
  # The names come from the app tests, so a name passed here or a run of
  # another package would silently test something else.
  if [ "$package" != app ] || [ $# -ne 1 ]; then
    usage
  fi
  # A test that needs a process of its own opens with
  # `if !test_isolated("name") {return}`, which skips it in the shared run.
  # That call is also the list of tests to run alone, so a new one touches
  # only its own file.
  mapfile -t isolated < <(
    grep -ohE 'test_isolated\("[a-z0-9_]+"\)' "$HERE"/tests/app/*.odin | cut -d'"' -f2 | sort -u
  )
  set --
else
  for ((i = 1; i <= $#; i++)); do
    if [ "${!i}" = -- ]; then
      runner_args=("${@:i+1}")
      set -- "${@:1:i-1}"
      break
    fi
  done
fi
export SDL_VIDEODRIVER="${SDL_VIDEODRIVER:-dummy}"
# WN_TARGET redirects the foreign imports to cross-build archives. Check
# the native archive paths only when Odin will use them.
artifacts=()
target=""
for flag in "$@"; do
  case "$flag" in -define:WN_TARGET=*) target="${flag#*=}" ;; esac
done
if [ "$package" = app ]; then artifacts+=(vendor/common-passwords.txt); fi
if [ -z "$target" ] || [ "$target" = '""' ]; then
  artifacts+=(build/libwndecoder.a)
  if [ "$package" = app ]; then
    artifacts+=(vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a build/libwnipc.a)
  fi
fi
for artifact in "${artifacts[@]}"; do
  if [ ! -f "$HERE/$artifact" ]; then
    printf 'Missing %s. Run `just stage` in %s before running Odin tests.\n' "$artifact" "$HERE" >&2
    exit 1
  fi
done
if [ "$package" = app ]; then bash "$HERE/scripts/observability.sh"; fi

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
  if (trap - TERM HUP; export SDL_VIDEODRIVER=dummy; exec "${TEST_COMMAND[@]}" "$fixture/test" "-tests:$check") >"$log_dir/$check.log" 2>&1; then
    : >"$log_dir/$check.passed"
  fi
}

run_tests() {
  "${TEST_COMMAND[@]}" "$fixture/test" "${runner_args[@]}"
  [ "${#isolated[@]}" -gt 0 ] || return 0
  local jobs="${WN_BUILD_JOBS:-$(getconf _NPROCESSORS_ONLN)}" check duration failed=()
  [ "$jobs" -ge 1 ] 2>/dev/null || jobs=1
  # Two tests capture to the one path WN_FOLDER_CAPTURE names; keep their order.
  [ -z "${WN_FOLDER_CAPTURE:-}" ] || jobs=1
  log_dir="$(mktemp -d "$HERE/build/odin-test.XXXXXX")"
  scratch+=("$log_dir")
  trap 'halt INT' INT
  trap 'halt TERM' TERM
  trap 'halt HUP' HUP
  for check in "${isolated[@]}"; do
    while [ "$(jobs -rp | wc -l)" -ge "$jobs" ]; do wait -n || true; done
    run_isolated "$check" &
  done
  wait
  trap - INT TERM HUP
  for check in "${isolated[@]}"; do
    if [ -e "$log_dir/$check.passed" ]; then
      duration="$(sed -nE 's/.*Finished 1 test in ([0-9][0-9a-zµ.]*)\. .*/\1/p' "$log_dir/$check.log" | tail -n 1)"
      if [ -n "$duration" ]; then printf '==> %s ok (%s)\n' "$check" "$duration"; else printf '==> %s ok\n' "$check"; fi
    else failed+=("$check"); fi
  done
  for check in "${failed[@]}"; do
    printf '==> %s failed\n' "$check"
    cat "$log_dir/$check.log"
  done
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
if [ -n "${WN_ODIN_TEST_BUILD_KEY:-}" ]; then
  source "$HERE/scripts/build-cache.sh"
  printf -v flags '%q ' "$package" "${LINK_ARGS[@]}" "$@"
  key="$(build_cache_key "$WN_ODIN_TEST_BUILD_KEY $flags")"
  variant="$(build_cache_key "$flags")"
  fixture="$HERE/build/odin-test-cache/$variant"
  if build_cache_fresh "$key" "$fixture/stamp" "$fixture/test"; then
    echo "==> native test cache hit: $package $*"
    run_tests
    exit 0
  fi
  rm -rf "$fixture"
  mkdir -p "$fixture"
else
  fixture="$(mktemp -d "$HERE/build/odin-test.XXXXXX")"
  scratch+=("$fixture")
fi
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
cp -a "$HERE/marmot" "$fixture/marmot"
for entry in themes lang vendor build; do
  ln -s "$HERE/$entry" "$fixture/$entry"
done
for helper in wn-archive wn-pdf wn-mesh wn-fbx wn-math wn-font wn-image; do
  ln -s "$HERE/build/$helper" "$fixture/$helper"
done
if [ "$(uname -s)" = Linux ]; then ln -s "$HERE/build/wn-ocarina" "$fixture/wn-ocarina"; fi
odin build "$fixture/$package" -build-mode:test -out:"$fixture/test" "${LINK_ARGS[@]}" "$@"
run_tests
if [ -n "${WN_ODIN_TEST_BUILD_KEY:-}" ]; then
  build_cache_store "$key" "$fixture/stamp" "$fixture/test"
fi
