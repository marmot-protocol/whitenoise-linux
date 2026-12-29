#!/usr/bin/env bash
# Native Linux only. `sources` stages pinned runtime source for offline builds;
# neither this nor a normal build downloads the opt-in translation model.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
if [ "$(uname -s)" != Linux ]; then exit 0; fi
stage() {
  local name="$1" dir="$2" expected archive digest
  expected="$(awk -v k="$name-source-file" '$1 == k && $2 == "=" {print $3}' "$HERE/DEPS_PIN")"
  if [ -n "$expected" ] && [ -f "$dir/.wn-source" ] && [ "$(cat "$dir/.wn-source")" = "$expected" ]; then
    return 0
  fi
  archive="$(bash "$HERE/scripts/fetch.sh" "$name-source")"
  digest="$(sha256sum "$archive" | cut -d' ' -f1)"
  if [ ! -f "$dir/.wn-source" ] || [ "$(cat "$dir/.wn-source")" != "$digest" ]; then
    rm -rf "$dir"
    mkdir -p "$dir"
    tar --no-same-owner -xzf "$archive" -C "$dir" --strip-components=1
    printf '%s\n' "$digest" > "$dir/.wn-source"
  fi
}
stage llama "$HERE/vendor/llama.cpp"
stage fasttext "$HERE/vendor/fasttext"
if [ "${1:-}" = sources ]; then exit 0; fi
source "$HERE/scripts/build-cache.sh"
CC_BIN="${CC:-cc}"
CXX_BIN="${CXX:-c++}"
PKG_CONFIG_BIN="$(command -v pkg-config)"
TRANS_ID="$(uname -sm); $($CC_BIN --version | head -n 1); $($CXX_BIN --version | head -n 1); $(cmake --version | head -n 1); $PKG_CONFIG_BIN; $("$PKG_CONFIG_BIN" --cflags --libs libcurl glib-2.0); ${CFLAGS:-}; ${CXXFLAGS:-}; ${CPPFLAGS:-}; ${LDFLAGS:-}"
TRANS_KEY="$(build_cache_key "$TRANS_ID" \
  "$HERE/scripts/build-translation.sh" \
  "$HERE/scripts/translation" \
  "$HERE/app/translate.cpp" \
  "$HERE/app/speech_download.h" \
  "$HERE/app/network_proxy.h" \
  "$HERE/app/proxy_credentials.h" \
  "$HERE/app/helper_ipc.c" \
  "$HERE/app/helper_ipc.h" \
  "$HERE/vendor/llama.cpp/.wn-source" \
  "$HERE/vendor/fasttext/.wn-source")"
if build_cache_fresh "$TRANS_KEY" "$HERE/build/translation.stamp" "$HERE/build/wn-translate"; then
  exit 0
fi
rm -f "$HERE/build/translation.stamp"
cmake -S "$HERE/scripts/translation" -B "$HERE/build/translation" \
  -DPKG_CONFIG_EXECUTABLE:FILEPATH="$PKG_CONFIG_BIN" -U '*TRANSLATION_IO*' \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER="$CC_BIN" \
  -DCMAKE_CXX_COMPILER="$CXX_BIN"
# The model graph sources can exhaust RAM under an unrestricted -j. Keep this
# independent of the host CPU count; packagers can explicitly lower it to one.
cmake --build "$HERE/build/translation" --target wn-translate --parallel "${WN_TRANSLATION_BUILD_JOBS:-2}"
cp "$HERE/build/translation/bin/wn-translate" "$HERE/build/wn-translate.next"
mv -f "$HERE/build/wn-translate.next" "$HERE/build/wn-translate"
build_cache_store "$TRANS_KEY" "$HERE/build/translation.stamp" "$HERE/build/wn-translate"
