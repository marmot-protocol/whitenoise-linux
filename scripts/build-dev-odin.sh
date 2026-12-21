#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
cd "$here"
mkdir -p build
exec 9>build/dev-odin.lock
flock 9
export LLVM_CONFIG=${LLVM_CONFIG:-llvm-config}
key=$({ grep '^odin-dev-src-file ' DEPS_PIN; "$LLVM_CONFIG" --version; sha256sum scripts/{build-dev-odin.sh,wn_reload.hpp} patches/odin-dev-reload.patch; } | sha256sum)
if [[ -x build/dev-odin && -f build/dev-odin.key && $(<build/dev-odin.key) == "$key" ]]; then exit 0; fi
src=$(mktemp -d "$here/build/odin-compiler.XXXXXX")
trap 'rm -rf "$src"' EXIT
archive=$(scripts/fetch.sh odin-dev-src)
tar -xzf "$archive" -C "$src" --strip-components=1 --wildcards '*/src/*' '*/build_odin.sh'
patch -s -d "$src" -p1 < patches/odin-dev-reload.patch
ln -s "$here/scripts/wn_reload.hpp" "$src/src/wn_reload.hpp"
echo '==> Building the development Odin compiler'
(cd "$src" && sh build_odin.sh release)
mv "$src/odin" build/dev-odin
printf '%s\n' "$key" > build/dev-odin.key
