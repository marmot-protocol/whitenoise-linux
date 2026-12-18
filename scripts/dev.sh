#!/usr/bin/env bash
# Rebuild Odin code in-process. The host owns the window; each library
# shuts down its workers and restores the session before replacing code.
# Unlock once per just dev session. The key stays in an anonymous memory file.
#
# Usage: just dev [data-dir]
# Env: WN_DEV_OPT (Odin flags), WN_DEV_CMD (default build/dev-cmd).
# Append commands such as 'state', 'select New group', or 'send hello'
# to WN_DEV_CMD to drive the running app. Needs inotify-tools.
set -uo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" != --dev-session ]; then
	mkdir -p "$HERE/build"
	cc -Wall -Wextra -Werror "$HERE/scripts/dev-session.c" -o "$HERE/build/dev-session.$$.next" || exit $?
	mv "$HERE/build/dev-session.$$.next" "$HERE/build/dev-session" || exit $?
	exec "$HERE/build/dev-session" bash "$HERE/scripts/dev.sh" --dev-session "$@"
fi
shift
OPT="${WN_DEV_OPT:--o:none -thread-count:6}"
if [[ $OSTYPE == linux* && ! $OPT =~ (^|[[:space:]])--?linker[:=] && $OPT != *-fuse-ld=* ]] &&
	"${ODIN_CLANG_PATH:-clang}" -fuse-ld=lld -Wl,--version -o /dev/null {WN_DEV_VAULT_FD}>&- >/dev/null 2>&1; then
	OPT+=" -linker:lld"
fi
export WN_DEV_CMD="${WN_DEV_CMD:-$HERE/build/dev-cmd}"
command -v inotifywait >/dev/null || { echo "just dev needs inotify-tools"; exit 1; }
"$HERE/scripts/build.sh" dev-stage {WN_DEV_VAULT_FD}>&- || exit $?
ODIN_ROOT_ARG=()
[ -d "$HERE/build/odin-root" ] && ODIN_ROOT_ARG=(ODIN_ROOT="$HERE/build/odin-root")
source "$HERE/scripts/dev-odin.sh"
hot=""
if use_dev_odin; then
	"$HERE/scripts/build-dev-odin.sh" {WN_DEV_VAULT_FD}>&- || exit $?
	hot=1
	dev_source=$HERE
	dev_root=$(odin root) || exit $?
	[[ ! -d $HERE/build/odin-root ]] || dev_root="$HERE/build/odin-root"
else
	echo '==> Stock Odin: only layout and motion can reload independently.'
fi
DEV_DIR=$(mktemp -d "$HERE/build/dev.XXXXXX")
MARMOT="$HERE/vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a"
pid=""
host_fd=""
last_source=""
last_layout=""
last_motion=""
layout_module=""
motion_module=""
module=""
patches=()
last_inputs=""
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
	rm -f "$DEV_DIR"/*.so "$DEV_DIR"/module* "$DEV_DIR"/*.next "$DEV_DIR"/*.index "$DEV_DIR"/*.full "$DEV_DIR"/*.rejected "$DEV_DIR"/*.o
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
		cc -shared -Wl,-soname,libmarmot-dev.so -o "$DEV_DIR/libmarmot-dev.so.next" \
			-Wl,--whole-archive "$MARMOT" -Wl,--no-whole-archive -lm -lpthread -ldl {WN_DEV_VAULT_FD}>&- || return $?
		mv "$DEV_DIR/libmarmot-dev.so.next" "$HERE/build/libmarmot-dev.so" || return $?
		last_host="" # A changed stable runtime needs a new host process.
	fi
	if [ "$host_hash" != "$last_host" ]; then
		cc -Wall -Wextra -Werror -rdynamic "$HERE/scripts/dev-host.c" -o "$DEV_DIR/dev-host.next" \
			$(pkg-config --cflags --libs sdl3) -ldl {WN_DEV_VAULT_FD}>&- || return $?
	fi
	if [[ -n $hot ]]; then
		hot_compile "$1" {WN_DEV_VAULT_FD}>&-
		return $?
	fi
	env "${ODIN_ROOT_ARG[@]}" odin build "$HERE/app" $OPT -build-mode:dynamic \
		-define:WN_DEV=true -define:WN_RELOAD=true -out:"$1" \
		"-extra-linker-flags:-Wl,-rpath,$HERE/build -Wl,--version-script=$HERE/scripts/dev-exports.map" {WN_DEV_VAULT_FD}>&-
}

# Catch edits reverted during a build, including files added and removed again.
abi_revision() {
	find -L "$HERE/app/nendo" "$HERE/app/motion" -printf '%p %i %C@\0' | sort -z | sha256sum
}

shared_sources() {
	if [[ -n $hot ]]; then
		# The compiler checks the parsed bytes. Only detect concurrent writes here.
		find "$HERE/app" "$HERE/marmot" "$HERE/themes" "$HERE/lang" -type f -printf '%p %i %C@\0' | sort -z | sha256sum
		return
	fi
	{
		find "$HERE/app" "$HERE/marmot" "$HERE/themes" "$HERE/lang" -type f \
			! -path "$HERE/app/nendo/layout.odin" ! -path "$HERE/app/motion/curves.odin" -print0 |
			sort -z | xargs -0 sha256sum
		sha256sum "$HERE/scripts/dev-host.c" "$HERE/scripts/dev-exports.map"
		printf '%s\n' "$native_hash"
	} | sha256sum
}

build_change() {
	local output package="" result=0
	if [[ -n $hot && -n ${HOST_PID:-} && $inputs == "$last_inputs" && ! -f $module.rejected ]]; then
		output="$DEV_DIR/patch-$generation.so"
		hot_compile "$output" "$DEV_DIR/change.o" {WN_DEV_VAULT_FD}>&- || result=$?
		if ((result == 0)); then
			if hot_link "$output" "$module" {WN_DEV_VAULT_FD}>&-; then
				package=patch
			fi
		elif ((result != 75)); then
			return "$result"
		fi
	elif [[ -z $hot && -n ${HOST_PID:-} && $source_hash == "$last_source" && ! -f $module.rejected && -n $layout_hash && -n $motion_hash ]]; then
		if [[ $layout_hash == "$last_layout" ]]; then
			package=motion
		elif [[ $motion_hash == "$last_motion" ]]; then
			package=nendo
		fi
	fi
	if [[ $package == nendo || $package == motion ]]; then
		output="$DEV_DIR/$package-$generation.so"
		# These two packages link only libc and libm, not the app's SDK libraries.
		env -u NIX_LDFLAGS -u NIX_CFLAGS_COMPILE "${ODIN_ROOT_ARG[@]}" odin build "$HERE/app/$package" \
			$OPT -build-mode:dynamic -no-entry-point -define:WN_PART=true -out:"$output" \
			{WN_DEV_VAULT_FD}>&- || return $?
	elif [[ -z $package ]]; then
		output="$DEV_DIR/app-$generation.so"
		build_module "$output" || return $?
	fi
	if [[ $(shared_sources) != "$source_hash" || $(abi_revision) != "$revision" ]]; then
		rm -f "$output"
		retry_build=1
		return 1
	fi
	if [[ $package == patch ]]; then
		patches+=("$output")
	elif [[ $package == nendo ]]; then
		layout_module=$output
	elif [[ $package == motion ]]; then
		motion_module=$output
	else
		module=$output
		patches=()
		layout_module=""
		motion_module=""
	fi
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
	inputs=$({ printf '%s\n' "$native_hash" "$host_hash"; find "$HERE/themes" "$HERE/lang" "$HERE/app" "$HERE/marmot" \
		-type f ! -name '*.odin' -print0 | sort -z | xargs -0 sha256sum; } | sha256sum) || continue
	revision=$(abi_revision) || continue
	source_hash=$(shared_sources) || continue
	layout_hash=$(sha256sum "$HERE/app/nendo/layout.odin" 2>/dev/null)
	motion_hash=$(sha256sum "$HERE/app/motion/curves.odin" 2>/dev/null)
	# A rejected patch requests one immediate rebuild. If that build fails,
	# wait for a save but never generate another delta against the bad base.
	if [[ -n $module && -f $module.full ]]; then mv "$module.full" "$module.rejected" || exit $?; fi
	if [[ $source_hash == "$last_source" && $inputs == "$last_inputs" && $layout_hash == "$last_layout" &&
		$motion_hash == "$last_motion" && -n ${HOST_PID:-} && ! -f $module.rejected ]]; then
		echo "==> unchanged source, keeping the running app"
	else
		generation=$((generation + 1))
		retry_build=0
		if build_change; then
			if [ "$host_hash" != "$last_host" ]; then
				stop
				mv "$DEV_DIR/dev-host.next" "$HERE/build/dev-host" || exit $?
				last_host="$host_hash"
			fi
			if [[ -n $hot ]]; then mv "$DEV_DIR/app.next" "$DEV_DIR/app.index" || exit $?; fi
			printf '%s\n' "$module" "$layout_module" "$motion_module" "${patches[@]}" > "$DEV_DIR/module.next" || exit $?
			mv "$DEV_DIR/module.next" "$DEV_DIR/module" || exit $?
			last_inputs="$inputs"
			last_source="$source_hash"
			last_layout="$layout_hash"
			last_motion="$motion_hash"
			if [ -z "${HOST_PID:-}" ]; then
				launch "$@"
			else
				# The host can exit between publication and the wakeup.
				{ (printf r); } >&"$host_fd" || true
			fi
			if [[ -z $layout_module && -z $motion_module && ${#patches[@]} == 0 ]]; then
				env "${ODIN_ROOT_ARG[@]}" "$HERE/scripts/vet-imports.sh" {WN_DEV_VAULT_FD}>&- || true
			fi
		else
			status=$?
			if ((retry_build)); then continue; fi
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
		if [[ -f $module.full ]]; then break; fi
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
	while read -r -t 0.015 -u "$watch_fd" changed; do :; done
done
