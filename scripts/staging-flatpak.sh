#!/usr/bin/env bash
set -euo pipefail

id=dev.ipf.whitenoise.staging
manifest=packaging/flatpak/staging-manifest.json
bundle=${1:?Expected output bundle path}
sha=${2:?Expected source SHA}
trap 'rm -f "$manifest"' EXIT
# Flatpak builds in a new directory every time. Mount build/ and vendor/
# directly so prebuilt dep packs (libmarmot_c.a, libwn_svg.a, staged assets)
# are reused inside the sandbox.
mkdir -p build vendor
rm -rf build/flatpak-repo

flatpak remote-add --user --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
# Write beside the original so the relative checkout source still resolves.
flatpak-builder --show-manifest packaging/flatpak/dev.ipf.whitenoise.yml |
  jq --arg id "$id" --arg root "$PWD" --arg prebuilt "${WN_PREBUILT_DEPS:-0}" '
    .id = $id | del(."app-id") |
    ."finish-args" |= map(if startswith("--env=SDL_APP_ID=") then "--env=SDL_APP_ID=" + $id else . end) |
    # Nothing publishes the debug extension, so strip instead of packing one.
    # Odin ships libraries for other CPUs, which strip rejects. It is removed
    # before packing.
    .modules |= map(."build-options" += if .name == "odin" then {"no-debuginfo":true} else {"strip":true} end) |
    ."build-options".env += {"CARGO_BUILD_JOBS":"6","WN_BUILD_JOBS":"6","CMAKE_BUILD_PARALLEL_LEVEL":"6"} |
    (.modules[] | select(.name == "whitenoise-linux")) |= (
      ."build-options".env += {"WN_STAGING":"1","CI":"true","WN_PREBUILT_DEPS":$prebuilt} |
      ."build-options"."build-args" += ["build", "vendor" | "--bind-mount=/run/build/whitenoise-linux/\(.)=\($root)/\(.)"] |
      ."build-commands" |= map(if . == "scripts/install-tree.sh /app dev.ipf.whitenoise" then "scripts/install-tree.sh /app " + $id else . end)
    )' > "$manifest"
# The container image already holds the runtime and SDK. Installing them for
# the user too would add 3 GB, so fetch only what is missing.
jq -r '."runtime-version" as $v | (.runtime, .sdk, ."sdk-extensions"[]) + "//" + $v' "$manifest" |
  while read -r ref; do
    flatpak info "$ref" >/dev/null 2>&1 || flatpak install --user -y --noninteractive flathub "$ref" </dev/null
  done
xvfb-run --auto-servernum flatpak-builder --user \
  --repo=build/flatpak-repo --disable-rofiles-fuse --force-clean --jobs=6 \
  --default-branch=staging --arch=x86_64 --subject="Built from $sha" \
  --state-dir=build/flatpak-state build/flatpak "$manifest"
xz_preload=/usr/local/lib/flatpak-xz.so
if [ ! -f "$xz_preload" ]; then
  cc -O2 -Wall -Wextra -shared -fPIC scripts/flatpak-xz.c -llzma -o build/flatpak-xz.so
  xz_preload="$PWD/build/flatpak-xz.so"
fi
LD_PRELOAD="$xz_preload" flatpak build-bundle --arch=x86_64 --runtime-repo=https://flathub.org/repo/flathub.flatpakrepo \
  build/flatpak-repo "$bundle" "$id" staging

flatpak install --user -y --noninteractive --reinstall "$bundle"
flatpak run --user --env=SDL_VIDEODRIVER=dummy --env=WN_SHOT=1 \
  --env=WN_VAULT_PW=ci-smoke "$id//staging"
root="$HOME/.var/app/$id/data"
test -s "$root/whitenoise-staging/vault.db"
test ! -e "$root/whitenoise"
