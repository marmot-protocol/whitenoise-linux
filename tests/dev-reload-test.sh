#!/usr/bin/env bash
# Actual code replacement in an isolated copy, without relays or user data.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" != --session ]; then
	"$HERE/scripts/build.sh" stage
	cc -Wall -Wextra -Werror "$HERE/scripts/dev-session.c" -o "$HERE/build/dev-session-test"
	exec "$HERE/build/dev-session-test" bash "$0" --session
fi
TASK_DIR=$(mktemp -d "$HERE/build/reload-test.XXXXXX")
pid=""
host_fd=""
cleanup() {
	if [ -n "$pid" ]; then
		if [ -n "$host_fd" ]; then exec {host_fd}>&-; fi
		wait "$pid" || true
	fi
	rm -rf "$TASK_DIR"
}
trap cleanup EXIT
cp -a "$HERE/app" "$TASK_DIR/app"
for entry in vendor marmot themes lang build; do ln -s "$HERE/$entry" "$TASK_DIR/$entry"; done
for helper in wn-image wn-archive wn-pdf wn-mesh wn-fbx wn-math wn-nes; do ln -s "$HERE/build/$helper" "$TASK_DIR/$helper"; done
if [ -d "$HERE/build/odin-root" ]; then export ODIN_ROOT="$HERE/build/odin-root"; fi
cc -shared -Wl,-soname,libmarmot-dev.so -o "$HERE/build/libmarmot-dev.so.next" \
	-Wl,--whole-archive "$HERE/vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a" -Wl,--no-whole-archive -lm -lpthread -ldl
mv "$HERE/build/libmarmot-dev.so.next" "$HERE/build/libmarmot-dev.so"
cc -Wall -Wextra -Werror -rdynamic "$HERE/scripts/dev-host.c" -o "$TASK_DIR/host" $(pkg-config --cflags --libs sdl3) -ldl
cc -Wall -Wextra -Werror "$HERE/tests/dev-host-test.c" -o "$TASK_DIR/host-test" $(pkg-config --cflags --libs sdl3) -ldl
"$TASK_DIR/host-test"
odin build "$TASK_DIR/app" -o:minimal -define:WN_DEV=true -out:"$TASK_DIR/seed"
export SDL_VIDEODRIVER=dummy XDG_CONFIG_HOME="$TASK_DIR/config" WN_DEV_CMD="$TASK_DIR/cmd"
for variable in ${!WN_TEST_@}; do unset "$variable"; done
cd "$TASK_DIR"
WN_SHOT=1 WN_SHOT_FRAME=5 WN_VAULT_PW=test ./seed "$TASK_DIR/data" > seed.log 2>&1
unset WN_VAULT_PW WN_SHOT WN_SHOT_FRAME
export WN_TEST_PREVIEW="$HERE/vendor/ufbx/data/max2009_cube_anim_6100_binary.fbx"

build_module() {
	odin build "$TASK_DIR/app" -o:none -thread-count:6 -build-mode:dynamic -define:WN_DEV=true -define:WN_RELOAD=true \
		"-extra-linker-flags:-Wl,-rpath,$HERE/build -Wl,--version-script=$HERE/scripts/dev-exports.map" -out:"$1"
}
probe() {
	printf 'package main\nimport "core:fmt"\nimport "base:runtime"\n@(init) reload_probe :: proc "contextless" () { context = runtime.default_context(); fmt.eprintln("reload-probe:%s") }\n' "$1" > app/reload_probe.odin
}
wait_log() {
	for _ in {1..150}; do
		if grep -q "$1" host.log; then return; fi
		kill -0 "$pid" 2>/dev/null || { cat host.log; return 1; }
		sleep 0.1
	done
	cat host.log
	return 1
}
wait_model_helper() {
	local child
	for _ in {1..150}; do
		if child=$(ps -o pid=,comm= --ppid "$pid" | awk '$2 == "wn-fbx" {print $1}') && [ -n "$child" ]; then
			printf '%s\n' "$child"
			return
		fi
		kill -0 "$pid" 2>/dev/null || { cat host.log >&2; return 1; }
		sleep 0.1
	done
	cat host.log >&2
	return 1
}
probe one
source "$HERE/scripts/dev-odin.sh"
if use_dev_odin; then
	"$HERE/scripts/build-dev-odin.sh" {WN_DEV_VAULT_FD}>&-
	dev_source=$TASK_DIR
	DEV_DIR=$TASK_DIR
	dev_root=$(odin root)
	hot_compile "$TASK_DIR/app-one.so" {WN_DEV_VAULT_FD}>&-
	mv app.next app.index
else
	build_module "$TASK_DIR/app-one.so"
fi
printf '%s\n' "$TASK_DIR/app-one.so" > module
coproc HOST { exec ./host --watcher "$TASK_DIR/module" "$TASK_DIR/data" > host.log 2>&1; }
pid=$! host_fd=${HOST[1]}
echo 'get page' >> cmd
wait_log 'devctl: page = Chats'
# An animated preview owns a live decoder even while its pane is not mounted.
helper_before=$(wait_model_helper)

if use_dev_odin; then
	# Both edits must run while the nonempty editing field blocks full reload.
	echo 'set editing keep-this-edit' >> cmd
	wait_log 'devctl: editing = "keep-this-edit"'
	changes=()
	for item in shell:banner_tick workers:live_tick; do
		name=${item#*:}
		sed -i "/^$name :: proc(/a\\	if ui.editing == \"keep-this-edit\" {fmt.eprintln(\"hot:$name\")}" "app/${item%:*}.odin"
		output="$TASK_DIR/$name.so"
		hot_compile "$output" "$TASK_DIR/change.o" {WN_DEV_VAULT_FD}>&-
		hot_link "$output" "$TASK_DIR/app-one.so" {WN_DEV_VAULT_FD}>&-
		mv app.next app.index
		changes+=("$output")
		printf '%s\n' "$TASK_DIR/app-one.so" '' '' "${changes[@]}" > module.next
		mv module.next module
		printf r >&"$host_fd"
		wait_log "hot:$name"
	done
	test "$(grep -c 'dev: switched 1 procedure,' host.log)" -eq 2
	echo 'set editing ' >> cmd
	wait_log 'devctl: editing = ""'
	# The sort specialization in the base still uses the original row stride.
	sed -i '/Row :: struct {/a\		padding: u64,
	s/Row{&record, class}/Row{0, \&record, class}/' app/export_worker.odin
	result=0
	hot_compile "$TASK_DIR/stride.so" "$TASK_DIR/change.o" {WN_DEV_VAULT_FD}>&- || result=$?
	test "$result" = 75
	cp "$HERE/app/export_worker.odin" app/export_worker.odin
	# A change outside a procedure body cannot use the running app's ABI.
	echo 'Reload_Extra :: struct {value: int}' >> app/reload_probe.odin
	result=0
	hot_compile "$TASK_DIR/rejected.so" "$TASK_DIR/change.o" {WN_DEV_VAULT_FD}>&- || result=$?
	test "$result" = 75
fi

# Probe the first call from a live frame, not just the library constructor.
part_probe() {
	local package=$1 file=$2 name=$3
	sed -i -e '/^package /a import "core:fmt"' \
		-e "/^$name :: proc(/a\\	@(static) reported: bool\\n	if !reported {fmt.eprintln(\"part-call:$name\"); reported = true}" \
		"app/$package/$file.odin"
	env -u NIX_LDFLAGS -u NIX_CFLAGS_COMPILE odin build "app/$package" -o:none -thread-count:6 \
		-build-mode:dynamic -no-entry-point -define:WN_PART=true -out:"$TASK_DIR/$package.so"
}
part_probe nendo layout calculate_final_layout
printf '%s\n' "$TASK_DIR/app-one.so" "$TASK_DIR/nendo.so" > module.next
mv module.next module
printf r >&"$host_fd"
wait_log 'part-call:calculate_final_layout'
part_probe motion curves decay
printf '%s\n' "$TASK_DIR/app-one.so" "$TASK_DIR/nendo.so" "$TASK_DIR/motion.so" > module.next
mv module.next module
printf r >&"$host_fd"
wait_log 'part-call:decay'
test "$helper_before" = "$(wait_model_helper)"
test -f nendo.so
test -f motion.so
if grep -q 'dev: reloaded, window=' host.log; then exit 1; fi
grep -q '/app-one.so' "/proc/$pid/maps"

# Syntax errors and invalid libraries must leave the current process usable.
echo 'invalid odin syntax' > app/reload_probe.odin
if build_module "$TASK_DIR/bad.so" > build-error.log 2>&1; then exit 1; fi
printf 'not an ELF library\n' > broken.so
printf '%s\n' "$TASK_DIR/broken.so" > module.next
mv module.next module
printf r >&"$host_fd"
wait_log 'dev: load failed:'
test -f broken.so.rejected
echo 'get selected' >> cmd
wait_log 'devctl: selected = -1'

probe two
build_module "$TASK_DIR/app-two.so"
echo 'set editing pending-edit' >> cmd
wait_log 'devctl: editing = "pending-edit"'
printf '%s\n' "$TASK_DIR/app-two.so" > module.next
mv module.next module
printf r >&"$host_fd"
sleep 0.5
if grep -q 'dev: reloaded, window=' host.log; then exit 1; fi
echo 'set editing ' >> cmd
wait_log 'dev: reloaded, window='
echo 'get page' >> cmd
wait_log 'reload-probe:two'
if kill -0 "$helper_before" 2>/dev/null; then exit 1; fi
helper_after=$(wait_model_helper)
for _ in {1..150}; do
	if [ "$(grep -c 'devctl: page = Chats' host.log)" -eq 2 ]; then break; fi
	sleep 0.1
done
test "$(grep -c 'devctl: page = Chats' host.log)" -eq 2
test "$(grep -c '^dev: window=' host.log)" -eq 1
window=$(sed -n 's/^dev: window=//p' host.log)
grep -q "^dev: reloaded, window=$window$" host.log
grep -q '/app-two.so' "/proc/$pid/maps"
if grep -qE '/(app-one|nendo|motion|banner_tick|live_tick)\.so( |$)' "/proc/$pid/maps"; then exit 1; fi
echo 'set editing quitting-edit' >> cmd
wait_log 'devctl: editing = "quitting-edit"'
exec {host_fd}>&-
host_fd=""
wait "$pid"
pid=""
if kill -0 "$helper_after" 2>/dev/null; then exit 1; fi
echo 'Reload passed: new code, same process/window, unlocked, old code unloaded; failures kept the app running.'
