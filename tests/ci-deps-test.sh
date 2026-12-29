#!/usr/bin/env bash
# Verify relocatable prebuilt stamps, container keys, and dep pack key determinism.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
source "$HERE/scripts/build-cache.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# 1. Relocatable prebuilt stamps survive checkout directory relocation.
dir_a="$tmp/work-a"
dir_b="$tmp/work-b"
mkdir -p "$dir_a/sub"
printf 'input-v1\n' > "$dir_a/input.txt"
printf 'binary-artifact-v1\n' > "$dir_a/sub/lib.a"

key_a="$(prebuilt_hash "$dir_a" "unit-test" input.txt)"
prebuilt_stamp_store "$dir_a" "$key_a" "$dir_a/prebuilt.stamp" sub/lib.a
prebuilt_stamp_fresh "$dir_a" "$key_a" "$dir_a/prebuilt.stamp" sub/lib.a

cp -a "$dir_a" "$dir_b"
key_b="$(prebuilt_hash "$dir_b" "unit-test" input.txt)"
test "$key_a" = "$key_b"
prebuilt_stamp_fresh "$dir_b" "$key_b" "$dir_b/prebuilt.stamp" sub/lib.a

# Tampering with an output invalidates the stamp.
printf 'tampered\n' > "$dir_b/sub/lib.a"
if prebuilt_stamp_fresh "$dir_b" "$key_b" "$dir_b/prebuilt.stamp" sub/lib.a; then
  echo "FAIL: tampered output accepted by prebuilt_stamp_fresh" >&2
  exit 1
fi

# Changing an input changes the key and invalidates the stamp.
printf 'binary-artifact-v1\n' > "$dir_b/sub/lib.a"
printf 'input-v2\n' > "$dir_b/input.txt"
key_b2="$(prebuilt_hash "$dir_b" "unit-test" input.txt)"
test "$key_a" != "$key_b2"
if prebuilt_stamp_fresh "$dir_b" "$key_b2" "$dir_b/prebuilt.stamp" sub/lib.a; then
  echo "FAIL: changed input key accepted by prebuilt_stamp_fresh" >&2
  exit 1
fi

# 2. Container and dep pack keys are valid 64-hex digests and deterministic.
for kind in native cross flatpak; do
  k1="$(bash "$HERE/scripts/ci-container.sh" key "$kind")"
  k2="$(bash "$HERE/scripts/ci-container.sh" key "$kind")"
  [[ "$k1" =~ ^[0-9a-f]{64}$ && "$k1" == "$k2" ]]
done

for target in linux-amd64 flatpak-amd64 android-arm64 cross-linux-amd64 cross-linux-arm64 cross-windows-amd64 darwin-arm64 darwin-amd64; do
  k1="$(bash "$HERE/scripts/ci-deps.sh" key "$target")"
  k2="$(bash "$HERE/scripts/ci-deps.sh" key "$target")"
  [[ "$k1" =~ ^[0-9a-f]{64}$ && "$k1" == "$k2" ]]
done

echo "ci-deps tests passed"
