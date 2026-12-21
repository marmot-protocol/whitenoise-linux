#!/usr/bin/env bash
# Sourced by the watcher and the isolated reload test. Custom flags select
# stock Odin because the dispatch ABI requires one unoptimized LLVM module.
use_dev_odin() {
	local config=${LLVM_CONFIG:-llvm-config} version targets target
	[[ $(uname -sm) == 'Linux x86_64' && -z ${WN_DEV_OPT:-} ]] || return 1
	command -v "$config" >/dev/null && command -v ld.lld >/dev/null || return 1
	version=$("$config" --version) || return 1
	[[ ${version%%.*} =~ ^(1[789]|2[012])$ ]] || return 1
	targets=$("$config" --targets-built) || return 1
	for target in X86 AArch64 ARM RISCV WebAssembly; do
		[[ " $targets " == *" $target "* ]] || return 1
	done
}

hot_compile() {
	local -a mode=()
	if [[ -n ${2:-} ]]; then mode=(WN_RELOAD_OBJECT="$2"); fi
	env -u WN_RELOAD_OBJECT ODIN_ROOT="$dev_root" WN_RELOAD_ROOT="$dev_source" WN_RELOAD_INDEX="$DEV_DIR/app.index" \
		WN_RELOAD_NEXT="$DEV_DIR/app.next" "${mode[@]}" \
		"$HERE/build/dev-odin" build "$dev_source/app" -o:none -thread-count:12 -linker:lld -use-single-module \
		-build-mode:dynamic -define:WN_DEV=true -define:WN_RELOAD=true -out:"$1" \
		"-extra-linker-flags:-Wl,-rpath,$HERE/build -Wl,-Bsymbolic"
}

hot_link() {
	# Only the base library supplies Odin symbols. Avoid adding SDK libraries
	# or running the Nix wrapper's search-path expansion for every save.
	env -u NIX_LDFLAGS -u NIX_CFLAGS_COMPILE ld.lld -shared -o "$1" "$DEV_DIR/change.o" --no-as-needed "$2"
}
