#!/usr/bin/env bash
# Rebuild Odin code in-process. The host owns the window; each library
# shuts down its workers and restores the session before replacing code.
# Unlock once per just dev session. The key stays in an anonymous memory file.
#
# Usage: just dev [data-dir]
# Env: WN_DEV_OPT (default -o:minimal), WN_DEV_CMD (default build/dev-cmd).
# Append commands such as 'state', 'select New group', or 'send hello'
# to WN_DEV_CMD to drive the running app. Needs inotify-tools.
set -uo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" != --dev-session ]; then
	mkdir -p "$HERE/build"
	cc -Wall -Wextra -Werror "$HERE/scripts/dev-session.c" -o "$HERE/build/dev-session.next" || exit $?
	mv "$HERE/build/dev-session.next" "$HERE/build/dev-session"
	exec "$HERE/build/dev-session" bash "$HERE/scripts/dev.sh" --dev-session "$@"
fi
shift
OPT="${WN_DEV_OPT:--o:minimal}"
if [[ $OSTYPE == linux* && ! $OPT =~ (^|[[:space:]])--?linker[:=] && $OPT != *-fuse-ld=* ]] &&
	"${ODIN_CLANG_PATH:-clang}" -fuse-ld=lld -Wl,--version -o /dev/null {WN_DEV_VAULT_FD}>&- >/dev/null 2>&1; then
	OPT+=" -linker:lld"
fi
export WN_DEV_CMD="${WN_DEV_CMD:-$HERE/build/dev-cmd}"
command -v inotifywait >/dev/null || { echo "just dev needs inotify-tools"; exit 1; }
"$HERE/scripts/build.sh" stage {WN_DEV_VAULT_FD}>&- || exit $?
ODIN_ROOT_ARG=()
[ -d "$HERE/build/odin-root" ] && ODIN_ROOT_ARG=(ODIN_ROOT="$HERE/build/odin-root")
DEV_DIR=$(mktemp -d "$HERE/build/dev.XXXXXX")
MARMOT="$HERE/vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a"
pid=""
host_fd=""
last_source=""
last_host=""
last_native=""
generation=0

# Prune staged trees at startup. Watch their parent for source replacements.
exec {watch_fd}< <(cd "$HERE" && exec inotifywait -mq -e close_write,moved_to,delete,create \
	--exclude '/(\.git|\.ngit|\.flatpak-builder|build|vendor)(/|$)' \
	--format '%w%f' -P -r @./{.git,.ngit,.flatpak-builder,build,vendor} . {WN_DEV_VAULT_FD}>&-)
watch_pid=$!
stop() {
	if [ -n "$pid" ]; then
		if [ -n "$host_fd" ]; then exec {host_fd}>&-; fi
		wait "$pid" 2>/dev/null || true
		pid=""
		host_fd=""
	fi
}
cleanup() {
	stop
	kill "$watch_pid" 2>/dev/null || true
	wait "$watch_pid" 2>/dev/null || true
	rm -f "$DEV_DIR"/app-*.so "$DEV_DIR"/module*
	rmdir "$DEV_DIR"
}
trap cleanup EXIT
trap 'exit 0' HUP INT TERM

build_module() {
	# Native helpers and SDK patches use the same staging rules as release builds.
	if [ -n "$last_native" ] && [ "$native_hash" != "$last_native" ]; then
		"$HERE/scripts/build.sh" stage {WN_DEV_VAULT_FD}>&- || return $?
	fi
	last_native="$native_hash"
	if [ ! -f "$HERE/build/libmarmot-dev.so" ] || [ "$MARMOT" -nt "$HERE/build/libmarmot-dev.so" ]; then
		cc -shared -Wl,-soname,libmarmot-dev.so -o "$HERE/build/libmarmot-dev.so.next" \
			-Wl,--whole-archive "$MARMOT" -Wl,--no-whole-archive -lm -lpthread -ldl {WN_DEV_VAULT_FD}>&- || return $?
		mv "$HERE/build/libmarmot-dev.so.next" "$HERE/build/libmarmot-dev.so" || return $?
		last_host="" # A changed stable runtime needs a new host process.
	fi
	if [ "$host_hash" != "$last_host" ]; then
		cc -Wall -Wextra -Werror -rdynamic "$HERE/scripts/dev-host.c" -o "$HERE/build/dev-host.next" \
			$(pkg-config --cflags --libs sdl3) -ldl {WN_DEV_VAULT_FD}>&- || return $?
	fi
	env "${ODIN_ROOT_ARG[@]}" odin build "$HERE/app" $OPT -build-mode:dynamic \
		-define:WN_DEV=true -define:WN_RELOAD=true -out:"$module" \
		"-extra-linker-flags:-Wl,-rpath,$HERE/build -Wl,--version-script=$HERE/scripts/dev-exports.map" {WN_DEV_VAULT_FD}>&-
}

launch() {
	: > "$WN_DEV_CMD"
	local host_stdout socket display=""; exec {host_stdout}>&1
	coproc HOST {
		# A noninteractive shell can inherit XDG_RUNTIME_DIR without WAYLAND_DISPLAY.
		if [[ -n ${XDG_RUNTIME_DIR:-} && -z ${WAYLAND_DISPLAY+x}${WAYLAND_SOCKET+x}${DISPLAY:-} &&
		      -z ${SDL_VIDEO_DRIVER:-}${SDL_VIDEODRIVER:-}${WN_DEV_AWAIT_DISPLAY:-} ]]; then
			for socket in "$XDG_RUNTIME_DIR"/wayland-*; do
				[[ -S $socket && -O $socket && ${socket##*/} =~ ^wayland-[0-9]+$ ]] || continue
				if [[ -n $display ]]; then
					display=""
					break
				fi
				display=${socket##*/}
			done
			if [[ -n $display ]]; then export WAYLAND_DISPLAY="$display"; fi
		fi
		exec "$HERE/build/dev-host" --watcher "$DEV_DIR/module" "$@" >&"$host_stdout" {host_stdout}>&- {watch_fd}<&-
	}
	pid=$! host_fd=${HOST[1]-}
	exec {host_stdout}>&-
}

while :; do
	host_hash=$(sha256sum "$HERE/scripts/dev-host.c")
	native_hash=$({ find "$HERE/app" -maxdepth 1 -type f \( -name '*.c' -o -name '*.cpp' -o -name '*.h' \) -print0 | sort -z | xargs -0 sha256sum; sha256sum "$HERE/DEPS_PIN" "$HERE/patches/"*.patch "$HERE/scripts/build.sh" "$HERE/scripts/apply-mdk-patches.sh"; } | sha256sum)
	source_hash=$({ find "$HERE/app" "$HERE/marmot" "$HERE/themes" "$HERE/lang" -type f -print0 | sort -z | xargs -0 sha256sum; sha256sum "$HERE/scripts/dev-host.c" "$HERE/scripts/dev-exports.map"; printf '%s\n' "$native_hash"; } | sha256sum)
	if [ "$source_hash" = "$last_source" ] && [ -n "${HOST_PID:-}" ]; then
		echo "==> unchanged source, keeping the running app"
	else
		generation=$((generation + 1))
		module="$DEV_DIR/app-$generation.so"
		if build_module; then
			if [ "$host_hash" != "$last_host" ]; then
				stop
				mv "$HERE/build/dev-host.next" "$HERE/build/dev-host" || exit $?
				last_host="$host_hash"
			fi
			printf '%s\n' "$module" > "$DEV_DIR/module.next"
			mv "$DEV_DIR/module.next" "$DEV_DIR/module" || exit $?
			last_source="$source_hash"
			if [ -z "${HOST_PID:-}" ]; then
				launch "$@"
			fi
			env "${ODIN_ROOT_ARG[@]}" "$HERE/scripts/vet-imports.sh" {WN_DEV_VAULT_FD}>&- || true
		else
			status=$?
			if [ -z "$last_source" ]; then exit "$status"; fi
			echo "==> build failed, waiting for source changes"
		fi
	fi
	while :; do
		if read -r -t 1 -u "$watch_fd" changed; then
			case "$changed" in
				*.odin|*.c|*.h|*.toml|*.po|*.map|*.patch|*.sh|*/DEPS_PIN) break ;;
			esac
		elif (($? <= 128)); then
			exit 1
		fi
		if [ -n "$pid" ] && [ -z "${HOST_PID:-}" ]; then
			# 75: the host lost its X display (dev-host.c display_lost).
			wait "$pid"
			status=$?
			pid="" host_fd=""
			if [ "$status" -eq 75 ]; then
				WN_DEV_AWAIT_DISPLAY=1 launch "$@"
			elif [ "$status" -ne 0 ]; then
				exit "$status"
			fi
		fi
	done
	while read -r -t 0.1 -u "$watch_fd" changed; do :; done
done
