#!/usr/bin/env bash
# Sourced by build.sh after staging or restoring the local stage.
APP_LIBS=("$HERE/build/libwnipc.a" "$HERE/build/libwndecoder.a" "$HERE/build/libwntimestamp.a" "$HERE/build/libwnws.a")
case "$(uname -s)" in
Linux)
  lld="$(clang -print-prog-name=ld.lld)"
  if [ ! -x "$lld" ]; then
    echo 'Install LLD to build the native Linux app.' >&2
    exit 1
  fi
  # Keep Marmot's OpenSSL private. Pin the same LLD executable the cache hashes.
  link_flags="-Wl,--exclude-libs=libmarmot_c.a --ld-path=\"$lld\""
  # Put Flatpak's /app/lib SDL ahead of the SDK's older system SDL.
  IFS=: read -ra lib_dirs <<<"${LIBRARY_PATH:-}"
  for dir in "${lib_dirs[@]}"; do
    if [ -n "$dir" ]; then
      link_flags+=" -L\"$dir\""
    fi
  done
  APP_ODIN_ARGS=(-use-separate-modules -linker:lld "-extra-linker-flags:$link_flags")
  APP_LIBS+=("$HERE/build/libwnappimage.a" "$HERE/build/libwntray.a" "$(command -v clang)" "$lld")
  ;;
Darwin) APP_LIBS+=("$HERE/build/libwnsparkle.a") ;;
OpenBSD) APP_LIBS+=("$HERE/build/libwnsandbox.a" "$HERE/build/sdl/lib/libSDL3.a") ;;
esac
if [ "${WN_STAGING:-0}" = 1 ]; then APP_ODIN_ARGS+=(-define:WN_STAGING=true); fi
APP_INPUTS=("$HERE/app" "$HERE/marmot" "$HERE/lang" "$HERE/themes" "$CROP" "$HERE/vendor/common-passwords.txt" "$HERE/build/observability-tokens.toml")
# Release builds need -o:speed for the STL orbit path.
APP_MODE=speed
if [ "${1:-}" = local ] && [ -z "${CI:-}" ]; then APP_MODE=local; fi
APP_OBJECT_KEY="$(native_compile_key "app Odin $APP_MODE $ODIN_ENV" "${APP_INPUTS[@]}")"
APP_KEY="$(native_key "app Odin $APP_MODE $APP_OBJECT_KEY $ODIN_LINK_ENV $MARMOT_LIB_KEY ${APP_ODIN_ARGS[*]}" "${APP_LIBS[@]}")"
# Local import warnings need not delay code generation.
vet_imports() {
  env "${ODIN_ROOT_ARG[@]}" "$HERE/scripts/vet-imports.sh"
}
if [[ $APP_MODE == local ]]; then
  vet_imports &
  vet_pid=$!
  trap 'wait "$vet_pid" || true' EXIT
fi
# Tests compile alongside the app; build.sh waits for APP_PID before running them.
APP_PID=''
if [ "${1:-}" = test ]; then
  (
    if [[ -n ${stage_fd:-} ]]; then exec {stage_fd}>&-; fi
    renice -n 10 -p "$BASHPID" >/dev/null 2>&1 || true
    native_odin_build app "$HERE/app" "$ACTIVE_ODIN" "$APP_MODE" "$APP_OBJECT_KEY" "$APP_KEY" "${APP_ODIN_ARGS[@]}"
  ) &
  APP_PID=$!
else
  native_odin_build app "$HERE/app" "$ACTIVE_ODIN" "$APP_MODE" "$APP_OBJECT_KEY" "$APP_KEY" "${APP_ODIN_ARGS[@]}"
fi
if [[ $APP_MODE == local ]]; then
  trap - EXIT
  wait "$vet_pid" || echo "==> warning: unused imports in app/ (fatal in CI)." >&2
elif ! vet_imports; then
  if [ -n "${CI:-}" ]; then
    echo "==> unused imports in app/. Remove them." >&2
    exit 1
  fi
  echo "==> warning: unused imports in app/ (fatal in CI)." >&2
fi

if [ -z "$APP_PID" ]; then echo "==> Done: $HERE/build/{smoke,app}"; fi
