#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flags=()
case ${1:-} in
  search.keyboard) check=search_keyboard_replay; scope=visual; flags=(-debug) ;;
  offline.send) check=offline_send_lifecycle; scope=isolated ;;
  *) echo 'Usage: just verify {search.keyboard|offline.send}' >&2; exit 2 ;;
esac
feature=$1
mkdir -p build/verify
out=$(mktemp -d "$PWD/build/verify/$1.XXXXXXXX")
echo "Evidence: $out"
private=$(mktemp -d)
finish() {
  rc=$?
  rm -rf "$private"
  if ((rc)); then
    echo "FAIL $feature" >"$out/summary.txt"
    tail -25 "$out/run.log" >&2
  fi
  cat "$out/summary.txt"
}
trap finish EXIT
scripts/build.sh stage >"$out/run.log" 2>&1
mkdir -m700 "$private"/{home,config,data,cache,run,tmp}
status=0
# Keep the compiler's library search paths, not the desktop session.
toolchain=()
if [[ -n ${IN_NIX_SHELL:-} ]]; then
  # The host's /usr/lib can otherwise supply an incompatible libmpv.
  read -ra dirs <<<"$(pkg-config --libs-only-L mpv sdl3 poppler-glib cairo libarchive libcurl)"
  for dir in "${dirs[@]}"; do
    LD_LIBRARY_PATH="${dir#-L}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  done
fi
for key in LD_LIBRARY_PATH ODIN_ROOT ODIN_CLANG_PATH NIX_LDFLAGS NIX_CFLAGS_COMPILE; do
  if [[ -v $key ]]; then toolchain+=("$key=${!key}"); fi
done
env -i PATH="$PATH" "${toolchain[@]}" \
  HOME="$private/home" XDG_CONFIG_HOME="$private/config" \
  XDG_DATA_HOME="$private/data" XDG_CACHE_HOME="$private/cache" XDG_RUNTIME_DIR="$private/run" \
  TMPDIR="$private/tmp" SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy CI=true \
  WN_TEST_WINDOW=1024x700 WN_VAULT_PW=disposable-replay WN_STRICT_UI=1 \
  WN_OFFLINE_SEED="${WN_OFFLINE_SEED:-}" \
  WN_TEST_MANIFEST="$out/manifest.tsv" WN_TIMINGS="$out/timings.json" \
  WN_VERIFY="$1" tests/odin.sh app "${flags[@]}" -- "-tests:$check" >>"$out/run.log" 2>&1 || status=$?
awk -F '\t' '$1=="INPUT" || $1=="PROOF" || $1=="COUNTEREXAMPLE"' "$out/run.log" >"$out/replay.tsv"
if [[ $feature == search.keyboard ]]; then
  awk -F '\t' '$1=="FRAME"' "$out/run.log" >"$out/frames.tsv"
fi
((status == 0)) || exit "$status"
grep -Fxq "$check"$'\t'"$scope"$'\tpassed' "$out/manifest.tsv"
case $feature in
  search.keyboard)
    test -s "$out/timings.json" && test -s "$out/frames.tsv" || exit 1
    grep -q $'^PROOF\tlanded\t' "$out/replay.tsv" ;;
  offline.send)
    grep -q $'^PROOF\toffline\\.send\t' "$out/replay.tsv" ;;
esac
{
  echo "PASS $feature"
  cat "$out/replay.tsv"
  if [[ $feature == search.keyboard ]]; then
    awk '/strict: marmot call on the UI thread/ {n++} END {print "Distinct strict UI stacks:", n+0}' "$out/run.log"
  fi
} >"$out/summary.txt"
