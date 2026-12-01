#!/usr/bin/env bash
# Keep build environments in job-local Podman containers.
set -euo pipefail

name="wn-ci-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}-${GITHUB_JOB:?}"
case "${1:-}" in
  start)
    kind="${2:?Expected native, cross, or flatpak}"
    args=()
    if ! command -v podman >/dev/null; then
      sudo apt-get update
      sudo apt-get install -y --no-install-recommends podman catatonit uidmap slirp4netns fuse-overlayfs
    fi
    quota=$(($(getconf _NPROCESSORS_ONLN) * 80000))
    if ((quota > 640000)); then quota=640000; fi
    limits=(--cpu-period 100000 --cpu-quota "$quota")
    case "$kind" in
      native | cross)
        definition="packaging/ci/Containerfile"
        if [ "$kind" = cross ]; then definition=packaging/cross/Containerfile; fi
        key=$(sha256sum "$definition" | cut -d' ' -f1)
        image="localhost/wn-ci-$kind:$key"
        if [ "$kind" = cross ]; then image="localhost/whitenoise-cross:$key"; fi
        if ! podman image exists "$image"; then
          podman build --layers "${limits[@]}" -f "$definition" -t "$image" "$(dirname "$definition")"
        fi
        if [ "$kind" = native ]; then
          args+=(--cap-drop=DAC_OVERRIDE --cap-drop=DAC_READ_SEARCH)
        fi
        ;;
      flatpak)
        image=ghcr.io/flathub-infra/flatpak-github-actions:gnome-50
        args+=(--privileged)
        ;;
      *)
        echo "Unknown CI container: $kind" >&2
        exit 2
        ;;
    esac

    podman run --detach --name "$name" --init "${limits[@]}" \
      -v "$GITHUB_WORKSPACE:/work" -v "$RUNNER_TEMP:$RUNNER_TEMP" \
      --workdir /work --entrypoint sleep "${args[@]}" "$image" infinity
    ;;
  debian-sdk-key)
    podman exec "$name" dpkg-query -W -f '${binary:Package}=${Version}\n' |
      LC_ALL=C sort | sha256sum | cut -d' ' -f1
    ;;
  run)
    . scripts/ci-job-vars.sh
    args=()
    for var in "${ci_job_vars[@]}"; do
      if [[ -v $var ]]; then args+=(--env "$var"); fi
    done
    result=0
    podman exec "${args[@]}" --env CI=true --env GITHUB_WORKSPACE=/work \
      "$name" bash -c 'export PATH="/opt/odin:$PATH"; exec bash --noprofile --norc -eo pipefail "$1"' \
      -- "${2:?Expected the workflow script path}" || result=$?
    if ((result != 0)); then
      podman exec "$name" bash -c 'cd /sys/fs/cgroup; for f in memory.max memory.peak memory.events; do
        if [[ -r $f ]]; then printf "%s:\n" "$f"; cat "$f"; fi
      done' >&2 || true
    fi
    exit "$result"
    ;;
  stop)
    podman rm --force --ignore "$name"
    ;;
  *)
    echo "Usage: $0 start <native|cross|flatpak> | debian-sdk-key | run <script> | stop" >&2
    exit 2
    ;;
esac
