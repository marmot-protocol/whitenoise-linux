#!/usr/bin/env bash
# Keep build environments in job-local Podman containers backed by prebuilt GHCR images.
set -euo pipefail

registry="${WN_CI_REGISTRY:-ghcr.io/marmot-protocol/whitenoise-linux}"

image_spec() {
  case "${1:?Expected native, cross, or flatpak}" in
    native)
      definition=packaging/ci/Containerfile
      context=packaging/ci
      key=$(sha256sum "$definition" | cut -d' ' -f1)
      ;;
    cross)
      definition=packaging/cross/Containerfile
      context=packaging/cross
      key=$(sha256sum "$definition" | cut -d' ' -f1)
      ;;
    flatpak)
      definition=packaging/flatpak/Containerfile
      context=.
      key=$(sha256sum "$definition" scripts/flatpak-xz.c | sha256sum | cut -d' ' -f1)
      ;;
    *)
      echo "Unknown CI container: $1" >&2
      exit 2
      ;;
  esac
  local_image="localhost/wn-ci-$1:$key"
  remote_image="$registry/ci-$1:$key"
}

ensure_podman() {
  if ! command -v podman >/dev/null; then
    sudo apt-get update
    sudo apt-get install -y --no-install-recommends podman catatonit uidmap slirp4netns fuse-overlayfs
  fi
}

case "${1:-}" in
  key)
    image_spec "${2:-}"
    printf '%s\n' "$key"
    ;;
  ref)
    image_spec "${2:-}"
    printf '%s\n' "$remote_image"
    ;;
  login)
    ensure_podman
    printf '%s' "${GHCR_TOKEN:?Missing GHCR_TOKEN}" | podman login ghcr.io -u "${GITHUB_ACTOR:?Missing GITHUB_ACTOR}" --password-stdin
    ;;
  build)
    kind="${2:-}"
    image_spec "$kind"
    ensure_podman
    podman build --layers -f "$definition" -t "$local_image" -t "$remote_image" "$context"
    ;;
  start)
    kind="${2:-}"
    image_spec "$kind"
    name="wn-ci-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}-${GITHUB_JOB:?}"
    args=()
    ensure_podman

    image="$local_image"
    if ! podman image exists "$image"; then
      if [[ ${WN_CI_PULL_IMAGES:-1} == 1 ]] && podman pull --quiet "$remote_image"; then
        image="$remote_image"
      else
        podman build --layers -f "$definition" -t "$local_image" "$context"
      fi
    fi

    case "$kind" in
      native) args+=(--cap-drop=DAC_OVERRIDE --cap-drop=DAC_READ_SEARCH) ;;
      flatpak) args+=(--privileged) ;;
    esac

    podman run --detach --name "$name" --init \
      -v "$GITHUB_WORKSPACE:/work" -v "$RUNNER_TEMP:$RUNNER_TEMP" \
      --workdir /work --entrypoint sleep "${args[@]}" "$image" infinity
    ;;
  debian-sdk-key)
    name="wn-ci-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}-${GITHUB_JOB:?}"
    podman exec "$name" dpkg-query -W -f '${binary:Package}=${Version}\n' |
      LC_ALL=C sort | sha256sum | cut -d' ' -f1
    ;;
  run)
    name="wn-ci-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}-${GITHUB_JOB:?}"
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
    name="wn-ci-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}-${GITHUB_JOB:?}"
    podman rm --force --ignore "$name"
    ;;
  *)
    echo "Usage: $0 key|ref|build|start <native|cross|flatpak> | debian-sdk-key | run <script> | stop" >&2
    exit 2
    ;;
esac
