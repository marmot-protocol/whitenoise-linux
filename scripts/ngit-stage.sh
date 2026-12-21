#!/usr/bin/env bash
set -euo pipefail

cache=/var/cache/wn-ci
root="$cache/worktree"
if ! mountpoint -q "$cache"; then
  echo 'ngit worker requires its isolated persistent cache mount.' >&2
  exit 1
fi
if [ ! -d "$root/.git" ]; then
  git init -q "$root"
fi
git -C "$root" fetch --no-tags --update-shallow "$GITHUB_WORKSPACE" "$GITHUB_SHA"
git -C "$root" checkout --force --detach FETCH_HEAD

# Worker images can lag the compiler pin. Use the same SDK as GitHub CI.
sdk="$root/packaging/ci/Containerfile"
version=$(sed -n 's/^ARG ODIN_VERSION=//p' "$sdk")
digest=$(sed -n 's/^ARG ODIN_SHA256=//p' "$sdk")
[[ $version =~ ^dev-[0-9]{4}-[0-9]{2}$ && $digest =~ ^[0-9a-f]{64}$ ]]
installed=$(odin version)
echo "Worker: $installed; project: $version"
if [[ ${installed##* version } != "$version" && ${installed##* version } != "$version-"* ]]; then
  archive="$cache/odin-$digest.tar.gz"
  if ! echo "$digest  $archive" | sha256sum --check --status 2>/dev/null; then
    curl -fsSL --retry 3 "https://github.com/odin-lang/Odin/releases/download/$version/odin-linux-amd64-$version.tar.gz" -o "$archive.part"
    echo "$digest  $archive.part" | sha256sum --check
    mv "$archive.part" "$archive"
  fi
  compiler=$(mktemp -d /tmp/wn-odin.XXXXXXXX)
  tar -xzf "$archive" -C "$compiler" --strip-components=1
  chmod +x "$compiler/odin"
  "$compiler/odin" version
  echo "$compiler" >>"$GITHUB_PATH"
fi
if [ ! -d "$cache/rustup" ]; then
  mkdir -p "$cache/rustup/toolchains"
  cp /usr/local/rustup/settings.toml "$cache/rustup/settings.toml"
  for toolchain in /usr/local/rustup/toolchains/*; do
    ln -s "$toolchain" "$cache/rustup/toolchains/${toolchain##*/}"
  done
fi
mkdir -p "$cache/cargo"
printf 'CARGO_HOME=%s\nRUSTUP_HOME=%s\n' "$cache/cargo" "$cache/rustup" >>"$GITHUB_ENV"
