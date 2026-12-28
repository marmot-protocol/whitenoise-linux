#!/usr/bin/env bash
set -euo pipefail

op=${1:?Expected start, run, push, pull, save, or stop}
shift
if [[ $GITHUB_EVENT_NAME == pull_request ]]; then
  case "$op" in
    start | run | stop) exec bash scripts/ci-container.sh "$op" "$@" ;;
    push | pull | save) exit 0 ;;
  esac
fi

state="$RUNNER_TEMP/wn-boat"
cli="$state/boat"
receipt="$state/sandbox.jsonl"
export BOAT_NO_UPDATE=1 BOAT_API_KEY="${BOAT_CI_KEY:?Missing the scoped Boat key}"

# Boat restores a snapshot through FUSE, then swaps in the real disk. A
# container started before the swap keeps the slow mount for its whole life.
hydrated() {
  local deadline=$((SECONDS + 300))
  until "$cli" info "$1" --json | jq -e '.sandbox.hydrated == true' >/dev/null; do
    if ((SECONDS >= deadline)); then return 1; fi
    sleep 2
  done
}

# Some hosts restore the same snapshot in 40 seconds, others in two minutes.
# Start three workers, keep the first one ready, and delete the others.
race() {
  local n pid running pids=() winner='' deadline=$((SECONDS + 420))
  rm -f "$state"/racer-*
  for n in 1 2 3; do
    # Bash ignores set -e in a function called from "if". Chain every step.
    "$cli" "${new[@]}" --from "$WN_BOAT_SNAPSHOT" >"$state/racer-$n.jsonl" &&
      hydrated "$(jq -r 'select(.event == "ready") | .id' "$state/racer-$n.jsonl")" &&
      touch "$state/racer-$n.won" &
    pids+=("$!")
  done
  while [[ -z $winner ]] && ((SECONDS < deadline)); do
    running=$(jobs -rp)
    for n in 1 2 3; do
      if [[ -z $winner && -e $state/racer-$n.won ]]; then winner=$n; fi
    done
    if [[ -z $running ]]; then break; fi
    sleep 1
  done
  for pid in "${pids[@]}"; do
    pkill -P "$pid" 2>/dev/null || true
    kill "$pid" 2>/dev/null || true
  done
  wait || true
  if [[ -n $winner ]]; then
    mv "$state/racer-$winner.jsonl" "$receipt"
    cat "$receipt"
  fi
  delete_workers "$state"/racer-*.jsonl || true
  [[ -n $winner ]]
}

# Delete every worker named in these receipts, then forget it.
delete_workers() {
  local file id failed=0
  for file in "$@"; do
    if [[ ! -s $file ]]; then continue; fi
    id=$(jq -r 'select(.event == "created") | .id' "$file")
    if [[ -z $id ]] || "$cli" delete "$id" --yes --json; then rm -f "$file"; else failed=1; fi
  done
  return "$failed"
}

if [[ $op == start ]]; then
  kind=${1:?Expected a build environment}
  size=${2:-large}
  mkdir -p "$state"
  curl -fsSL 'https://github.com/ariana-dot-dev/agent-server/releases/download/boat-cli-v1.0.105/boat-linux-x64' -o "$cli"
  printf '%s  %s\n' 9f2fb5529ad7ca58e4d724bb6bfcd6ff94cb3077a7c12a0941e501aa0e9335ec "$cli" | sha256sum -c -
  chmod 700 "$cli"
  printf '%s\n' "$kind" >"$state/kind"
  new=(new --type "$size" --name "wn-gh-$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT-$GITHUB_JOB-$(hostname -s)"
    --environment wn-github-build --ttl 11400 --json)
  # A snapshot holds the SDK image, crates and Cargo output from the last run
  # with these dependencies. It only saves time: without one, build from blank.
  rm -f "$state/warm"
  if [[ -n ${WN_BOAT_SNAPSHOT:-} && ${WN_BOAT_COLD:-} == true ]]; then
    "$cli" "${new[@]}" | tee "$receipt"
  elif [[ -n ${WN_BOAT_SNAPSHOT:-} ]]; then
    if race; then
      touch "$state/warm"
    else
      echo "::warning::Could not start from Boat snapshot $WN_BOAT_SNAPSHOT. Building from blank."
      "$cli" "${new[@]}" | tee "$receipt"
    fi
  else
    "$cli" "${new[@]}" --no-snapshots | tee "$receipt"
  fi
fi

if [[ $op == stop ]]; then
  # A racer still listed here is one that could not be deleted earlier.
  delete_workers "$receipt" "$state"/racer-*.jsonl
  exit 0
fi

id=$(jq -er 'select(.event == "ready") | .id' "$receipt")
kind=$(<"$state/kind")
case "$op" in
  start)
    git archive --format=tar.gz HEAD >"$state/source.tar.gz"
    "$cli" scp "$state/source.tar.gz" "$id:wn-source.tar.gz"
    if [[ -e $state/warm ]]; then
      # Cargo compares nanosecond mtimes, which snapshots round. Restore them,
      # then replace only source files whose contents changed.
      "$cli" ssh "$id" -- 'set -e
        python3 wn-ci/scripts/ci-mtimes.py restore wn-mtimes
        mkdir wn-source wn-runner-temp
        tar xzf wn-source.tar.gz -C wn-source
        rsync -rlpc --delete --exclude=/vendor --exclude=/build wn-source/ wn-ci/
        rm -rf wn-source wn-source.tar.gz'
    else
      "$cli" ssh "$id" -- 'mkdir wn-ci wn-runner-temp && tar xzf wn-source.tar.gz -C wn-ci && rm wn-source.tar.gz'
    fi
    if [[ $kind != openbsd ]]; then
      printf 'bash scripts/ci-container.sh start %q\n' "$kind" >"$state/start.sh"
      WN_BOAT_HOST_STEP=1 bash "$0" run "$state/start.sh"
    fi
    ;;
  run)
    . scripts/ci-job-vars.sh
    {
      printf '%s\n' 'set -euo pipefail' 'cd "$HOME/wn-ci"' \
        'export GITHUB_WORKSPACE="$PWD" RUNNER_TEMP="$HOME/wn-runner-temp"'
      for var in "${ci_job_vars[@]}"; do
        if [[ $var == RUNNER_TEMP ]]; then continue; fi
        if [[ -v $var ]]; then printf 'export %s=%q\n' "$var" "${!var}"; fi
      done
      if [[ $kind == openbsd || ${WN_BOAT_HOST_STEP:-} == 1 ]]; then
        cat -- "${1:?Expected a workflow script}"
      else
        printf '%s\n' 'step=$(mktemp "$RUNNER_TEMP/step.XXXXXXXX")' 'trap '\''rm -f "$step"'\'' EXIT'
        printf 'printf %%s %q > "$step"\n' "$(<"${1:?Expected a workflow script}")"
        printf '%s\n' 'bash scripts/ci-container.sh run "$step"'
      fi
    } | "$cli" ssh "$id" -- 'bash -s'
    ;;
  push)
    tar -cf - -- "$@" | "$cli" ssh "$id" -- 'cd "$HOME/wn-ci" && tar -xf -'
    ;;
  pull)
    printf -v paths ' %q' "$@"
    "$cli" ssh "$id" -- "cd \"\$HOME/wn-ci\" && tar -cf - --$paths" | tar -xf -
    ;;
  save)
    # Replace the snapshot when the inputs that decide a warm start changed.
    name=${WN_BOAT_SNAPSHOT:?Expected a snapshot name}
    # An untagged image is one that a newer Flatpak SDK image replaced.
    images=$("$cli" ssh "$id" -- "podman images --digests --format '{{.Digest}}' ghcr.io/flathub-infra/flatpak-github-actions")
    key=$({ echo "$images"; git ls-tree -r HEAD -- DEPS_PIN patches packaging/{ci,android,flatpak} svg-decoder/Cargo.lock \
      scripts/android-{deps,sdk}.sh scripts/staging-flatpak.sh scripts/ci-container.sh scripts/ci-mtimes.py; } |
      sha256sum | cut -d' ' -f1)
    if [[ $("$cli" ssh "$id" -- 'cat wn-warm-key 2>/dev/null || true') == "$key" ]]; then
      echo "Boat snapshot $name already matches these dependencies."
      exit 0
    fi
    printf 'bash scripts/ci-container.sh stop\n' >"$state/stop.sh"
    WN_BOAT_HOST_STEP=1 bash "$0" run "$state/stop.sh"
    # Restoring takes time in proportion to size. Drop outputs that every run
    # makes again, and the Rust manuals (66,000 files).
    "$cli" ssh "$id" -- "set -e
      rm -rf wn-ci/build/{flatpak,flatpak-repo,odin-test-cache} wn-ci/build/{,flatpak-app/build/}app{,.link.stamp}
      rm -rf {.local/share/containers/storage/volumes/*/_data,wn-ci/build/flatpak-app/build/rustup}/toolchains/*/share/doc
      podman image prune -f
      rm -rf wn-runner-temp wn-ci/nightly-output wn-ci/AppDir wn-ci/*.AppImage wn-ci/linuxdeploy wn-ci/appimagetool
      echo $key >wn-warm-key
      shopt -s nullglob # Flatpak's volume has no Cargo files.
      python3 wn-ci/scripts/ci-mtimes.py record wn-mtimes wn-ci .local/share/containers/storage/volumes/wn-*-*
      sync"
    "$cli" snapshot "$id" "$name" --json
    ;;
  *)
    echo "Unknown Boat operation: $op" >&2
    exit 2
    ;;
esac
