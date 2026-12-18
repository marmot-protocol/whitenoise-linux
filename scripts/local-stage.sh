#!/usr/bin/env bash
# Linux developer builds trust the installed SDK and vendor tree until just stage.
local_stage_inputs() {
  local flags
  flags="$(env -u CARGO_BUILD_JOBS | LC_ALL=C sort | sed -n -E '/^(CC|CXX|AR|CC_.*|CXX_.*|AR_.*|CFLAGS.*|CXXFLAGS.*|CPPFLAGS.*|LDFLAGS.*|LIBRARY_PATH|CPATH|C_INCLUDE_PATH|CPLUS_INCLUDE_PATH|RUST.*|CARGO_(ENCODED_RUSTFLAGS|BUILD_.*|TARGET_.*|PROFILE_.*)|PKG_CONFIG.*|OPENSSL.*|LIBSQLITE3.*|SQLITE3.*|PRODUCT_ANALYTICS_EXPORT|WN_STAGING|ODIN_ROOT|ODIN_CLANG_PATH|PATH)=/p' | sha256sum)" || return
  build_cache_key "$flags" "$HERE/DEPS_PIN" "$HERE/scripts" "$HERE/patches" \
    "$HERE"/app/*.{c,cpp,h} "$HERE/assets/fonts" "$HERE"/{math,model,nes,svg}-decoder \
    "$HERE/tests/smoke" "$HERE/marmot"
}

local_stage_outputs() {
  local root=$1
  local -a smoke=()
  if [[ $2 == local ]]; then smoke=("$HERE/build/smoke"); fi
  # Check replacement, removal and mode changes without reading the Rust archive.
  stat -L --printf='%n\0%d:%i:%f:%s:%z\0' \
    "${smoke[@]}" "$HERE/build"/wn-{archive,fbx,font,image,location,math,mesh,nes,ocarina,pdf,stt,translate,tts} \
    "$HERE/build"/libwn{appimage,decoder,ipc,timestamp,tray,ws}.a \
    "$HERE/build/tts-lib"/lib{onnxruntime,sherpa-onnx-c-api}.so \
    "$HERE/vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a" \
    "$HERE/vendor/common-passwords.txt" "$CROP" "$HERE/vendor/fonts"/* \
    "$HERE/vendor/emoji-catalog.tsv" "$HERE/vendor/emoji"/{noto,twemoji,openmoji}{,.bin} \
    "$root"/{base,core,shared,vendor/sdl3} "$root/vendor/stb/lib/stb_truetype.a" \
    "$root/vendor/cgltf/lib/cgltf.a" | sha256sum | cut -d' ' -f1
}

local_stage_fresh() {
  local inputs outputs overlay current kind
  [[ -f $LOCAL_STAMP ]] || return 1
  read -r kind inputs outputs overlay NATIVE_COMPILE_ENV NATIVE_ENV ODIN_ENV ODIN_LINK_ENV MARMOT_LIB_KEY <"$LOCAL_STAMP" || return 1
  [[ $inputs == "$LOCAL_INPUTS" && -n $ODIN_LINK_ENV ]] || return 1
  [[ $1 == dev-stage || ( $kind == local && -n $MARMOT_LIB_KEY ) ]] || return 1
  ODIN_ROOT_ARG=()
  if [[ $overlay == 1 ]]; then
    ACTIVE_ODIN="$HERE/build/odin-root"
    ODIN_ROOT_ARG=(ODIN_ROOT="$ACTIVE_ODIN")
  else
    ACTIVE_ODIN="$(odin root)" || return 1
    ACTIVE_ODIN=${ACTIVE_ODIN%/}
  fi
  current="$(local_stage_outputs "$ACTIVE_ODIN" "$kind" 2>/dev/null)" || return 1
  [[ $outputs == "$current" ]]
}

local_stage_store() {
  local outputs overlay=0 tmp
  [[ -z ${OVERLAY:-} ]] || overlay=1
  outputs="$(local_stage_outputs "$ACTIVE_ODIN" "$1")"
  tmp="$(mktemp "$LOCAL_STAMP.XXXXXX")"
  printf '%s %s %s %s %s %s %s %s %s\n' "$1" "$LOCAL_INPUTS" "$outputs" "$overlay" \
    "$NATIVE_COMPILE_ENV" "$NATIVE_ENV" "$ODIN_ENV" "$ODIN_LINK_ENV" "${MARMOT_LIB_KEY:-}" >"$tmp"
  mv -f "$tmp" "$LOCAL_STAMP"
}
