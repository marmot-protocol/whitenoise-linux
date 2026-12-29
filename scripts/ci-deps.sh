#!/usr/bin/env bash
# Content-addressed prebuilt dependency packs stored in GHCR as OCI artifacts.
# Eliminates recompiling marmot-c, resvg, llama.cpp, vcpkg, and Flatpak base
# modules on every commit while falling back cleanly to building from source.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
cd "$HERE"

registry="${WN_CI_REGISTRY:-ghcr.io/marmot-protocol/whitenoise-linux}"
ORAS_VERSION=1.5.0
ORAS_LINUX_AMD64_SHA256=a3f9600ede822fa0eacc1160cb27243c1253f62cf2ddada7bebe203c551e6bb6
ORAS_DARWIN_ARM64_SHA256=a863b01fcd45366c9eb203a4a3665675d23201ea50c86c180cfcd66c25d00360

hash_cmd() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$@"
  else
    gsha256sum "$@"
  fi
}

ensure_oras() {
  if command -v oras >/dev/null 2>&1; then
    command -v oras
    return 0
  fi
  local os arch url sha cache bin tmp
  os="$(uname -s)"
  arch="$(uname -m)"
  case "$os:$arch" in
    Linux:x86_64)
      url="https://github.com/oras-project/oras/releases/download/v${ORAS_VERSION}/oras_${ORAS_VERSION}_linux_amd64.tar.gz"
      sha="$ORAS_LINUX_AMD64_SHA256"
      ;;
    Darwin:arm64)
      url="https://github.com/oras-project/oras/releases/download/v${ORAS_VERSION}/oras_${ORAS_VERSION}_darwin_arm64.tar.gz"
      sha="$ORAS_DARWIN_ARM64_SHA256"
      ;;
    *)
      return 1
      ;;
  esac
  cache="${RUNNER_TEMP:-/tmp}/wn-oras-${ORAS_VERSION}"
  bin="$cache/oras"
  if [ ! -x "$bin" ]; then
    mkdir -p "$cache"
    tmp="$(mktemp "$cache/oras.XXXXXX.tar.gz")"
    curl -fsSL --retry 3 "$url" -o "$tmp"
    printf '%s  %s\n' "$sha" "$tmp" | hash_cmd -c --status
    tar -xzf "$tmp" -C "$cache" oras
    rm -f "$tmp"
    chmod +x "$bin"
  fi
  printf '%s\n' "$bin"
}

dep_key() {
  local target="${1:?Expected target}"
  local inputs=(DEPS_PIN)
  local image_key=""
  case "$target" in
    linux-amd64)
      image_key="$(bash scripts/ci-container.sh key native)"
      inputs+=(patches svg-decoder assets/fonts scripts/build-translation.sh scripts/translation scripts/build-tts.sh scripts/build-emoji.sh)
      ;;
    flatpak-amd64)
      image_key="$(bash scripts/ci-container.sh key flatpak)"
      inputs+=(patches svg-decoder assets/fonts packaging/flatpak/dev.ipf.whitenoise.yml scripts/build-translation.sh scripts/translation scripts/build-tts.sh scripts/build-emoji.sh)
      ;;
    android-arm64)
      image_key="$(bash scripts/ci-container.sh key native)"
      inputs+=(patches svg-decoder assets/fonts packaging/android/deps-manifest.json scripts/android-deps.sh scripts/android-sdk.sh scripts/build-emoji.sh)
      ;;
    cross-linux-amd64 | cross-linux-arm64 | cross-windows-amd64)
      image_key="$(bash scripts/ci-container.sh key cross)"
      inputs+=(patches svg-decoder assets/fonts packaging/cross/vcpkg.json scripts/cross-toolchain.sh scripts/cross-deps.sh scripts/build-emoji.sh)
      ;;
    darwin-arm64 | darwin-amd64)
      image_key="$(hash_cmd scripts/macos-setup.sh | cut -d' ' -f1)"
      inputs+=(patches svg-decoder assets/fonts packaging/cross/vcpkg.json scripts/cross-toolchain.sh scripts/cross-deps.sh scripts/build-emoji.sh)
      ;;
    *)
      echo "Unknown dep pack target: $target" >&2
      exit 2
      ;;
  esac
  source scripts/build-cache.sh
  prebuilt_hash "$HERE" "ci-deps-v1 $target $image_key" "${inputs[@]}"
}

dep_ref() {
  local target="$1"
  printf '%s/deps-%s:%s\n' "$registry" "$target" "$(dep_key "$target")"
}

# Collect existing paths into an archive. Missing optional paths are skipped.
pack_paths() {
  local archive="$1"
  shift
  local existing=() p
  for p in "$@"; do
    if [ -e "$p" ] || [ -L "$p" ]; then
      existing+=("$p")
    fi
  done
  if [ "${#existing[@]}" -eq 0 ]; then
    echo "No prebuilt dependency outputs found to pack." >&2
    return 1
  fi
  mkdir -p "$(dirname "$archive")"
  tar --no-same-owner -I 'zstd -T0 -6' -cf "$archive" "${existing[@]}"
}

common_vendor_paths=(
  vendor/emoji
  vendor/emoji-catalog.tsv
  vendor/emoji-licenses
  vendor/.emoji-bundle
  vendor/fonts
  vendor/fonts.stamp
  vendor/common-passwords.txt
  vendor/common-passwords.LICENSE
  vendor/crop-circles
  vendor/bragi
  vendor/ufbx
)

pack_target() {
  local target="${1:?Expected target}"
  local archive="${2:?Expected output archive path}"
  case "$target" in
    linux-amd64)
      pack_paths "$archive" \
        vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a \
        vendor/mdk/crates/marmot-c/output/include/marmot.h \
        vendor/mdk/crates/marmot-c/output/.mdk-patches \
        build/prebuilt-mdk.stamp \
        build/libwn_svg.a \
        build/prebuilt-svg.stamp \
        build/wn-translate \
        build/translation.stamp \
        vendor/llama.cpp/.wn-source \
        vendor/fasttext/.wn-source \
        build/fbx/ufbx.o \
        build/fbx/ufbx.stamp \
        build/odin-root \
        build/odin-root.stamp \
        vendor/sherpa-onnx \
        build/tts-lib \
        "${common_vendor_paths[@]}"
      ;;
    flatpak-amd64)
      pack_paths "$archive" \
        build/flatpak-state/cache \
        vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a \
        vendor/mdk/crates/marmot-c/output/include/marmot.h \
        vendor/mdk/crates/marmot-c/output/.mdk-patches \
        build/prebuilt-mdk.stamp \
        build/libwn_svg.a \
        build/prebuilt-svg.stamp \
        vendor/llama.cpp/.wn-source \
        vendor/fasttext/.wn-source \
        vendor/sherpa-onnx \
        build/tts-lib \
        "${common_vendor_paths[@]}"
      ;;
    android-arm64)
      local out="build/cross/android-arm64"
      pack_paths "$archive" \
        "$out/libmarmot_c.a" \
        "$out/libwn_svg.a" \
        "$out/prebuilt-rust.stamp" \
        "$out/prefix" \
        "$out/stb" \
        "$out/deps.stamp" \
        "$out/sdl.stamp" \
        "$out/stb.stamp" \
        "$out/vcpkg.stamp" \
        "$out/mpv.stamp" \
        "$out/SDL/LICENSE.txt" \
        "$out/SDL/android-project/app/src/main/java/org/libsdl/app" \
        "$out/libplacebo/LICENSE" \
        "$out/mpv/LICENSE.GPL" \
        "$out/mpv/LICENSE.LGPL" \
        "$out/mpv/Copyright" \
        "${common_vendor_paths[@]}"
      ;;
    cross-linux-amd64 | cross-linux-arm64 | cross-windows-amd64 | darwin-arm64 | darwin-amd64)
      local sub="${target#cross-}"
      local out="build/cross/$sub"
      pack_paths "$archive" \
        "$out/libmarmot_c.a" \
        "$out/libwn_svg.a" \
        "$out/prebuilt-rust.stamp" \
        "$out/fbx/ufbx.o" \
        "$out/ufbx.cache" \
        "$out/sysroot" \
        "$out/sysroot.stamp" \
        "$out/sdl" \
        "$out/sdl.stamp" \
        "$out/vcpkg-installed" \
        "$out/vcpkg.stamp" \
        "$out/mpv-stage" \
        "$out/mpv.stamp" \
        "$out/sherpa-onnx" \
        "$out/sherpa-onnx.stamp" \
        "${common_vendor_paths[@]}"
      ;;
    *)
      echo "Unknown dep pack target: $target" >&2
      exit 2
      ;;
  esac
}

op="${1:-}"
shift || true
case "$op" in
  key)
    dep_key "${1:-}"
    ;;
  ref)
    dep_ref "${1:-}"
    ;;
  exists)
    oras="$(ensure_oras)" || exit 1
    ref="$(dep_ref "${1:-}")"
    "$oras" manifest fetch "$ref" >/dev/null 2>&1
    ;;
  login)
    oras="$(ensure_oras)"
    printf '%s' "${GHCR_TOKEN:?Missing GHCR_TOKEN}" | "$oras" login ghcr.io -u "${GITHUB_ACTOR:?Missing GITHUB_ACTOR}" --password-stdin
    ;;
  pull)
    target="${1:?Expected target}"
    oras="$(ensure_oras)" || { echo "ci-deps: oras unavailable; building from source."; exit 1; }
    ref="$(dep_ref "$target")"
    tmp="$(mktemp -d "${RUNNER_TEMP:-/tmp}/wn-deps-pull.XXXXXX")"
    trap 'rm -rf "$tmp"' EXIT
    if ! "$oras" pull --output "$tmp" "$ref" >/dev/null 2>&1; then
      echo "ci-deps: miss for $ref; will build from source."
      exit 1
    fi
    archive="$tmp/deps.tar.zst"
    if [ ! -f "$archive" ]; then
      echo "ci-deps: invalid artifact $ref (missing deps.tar.zst)." >&2
      exit 1
    fi
    tar_owner=()
    if [ "$(uname -s)" = Linux ]; then tar_owner=(--no-same-owner); fi
    tar "${tar_owner[@]}" -I 'zstd -d -T0' -xf "$archive" -C "$HERE"
    echo "==> Pulled prebuilt deps: $ref"
    ;;
  pack)
    pack_target "${1:-}" "${2:-}"
    ;;
  push)
    target="${1:?Expected target}"
    archive="${2:?Expected archive path}"
    test -s "$archive"
    oras="$(ensure_oras)"
    ref="$(dep_ref "$target")"
    dir="$(dirname "$archive")"
    base="$(basename "$archive")"
    if [ "$base" != deps.tar.zst ]; then
      ln -sf "$(realpath "$archive")" "$dir/deps.tar.zst"
    fi
    (cd "$dir" && "$oras" push "$ref" "deps.tar.zst:application/vnd.whitenoise.deps.v1.tar+zstd")
    (cd "$dir" && "$oras" tag "$ref" latest)
    echo "==> Pushed prebuilt deps: $ref"
    ;;
  *)
    echo "Usage: $0 key|ref|exists|pull <target> | pack|push <target> <archive.tar.zst>" >&2
    exit 2
    ;;
esac
