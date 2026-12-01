#!/usr/bin/env bash
set -euo pipefail

id=dev.ipf.whitenoise.staging
manifest=packaging/flatpak/staging-manifest.json
bundle=${1:?Expected output bundle path}
sha=${2:?Expected source SHA}
trap 'rm -f "$manifest"' EXIT

flatpak remote-add --user --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
# Write beside the original so the relative checkout source still resolves.
flatpak-builder --show-manifest packaging/flatpak/dev.ipf.whitenoise.yml |
  jq --arg id "$id" '
    .id = $id | del(."app-id") |
    ."finish-args" |= map(if startswith("--env=SDL_APP_ID=") then "--env=SDL_APP_ID=" + $id else . end) |
    ."build-options".env += {"CARGO_BUILD_JOBS":"2","WN_BUILD_JOBS":"6","CMAKE_BUILD_PARALLEL_LEVEL":"6"} |
    (.modules[] | select(.name == "whitenoise-linux")) |= (
      ."build-options".env += {"WN_STAGING":"1","CARGO_PROFILE_RELEASE_LTO":"off","CARGO_PROFILE_RELEASE_CODEGEN_UNITS":"8"} |
      ."build-commands" |= map(if . == "scripts/install-tree.sh /app dev.ipf.whitenoise" then "scripts/install-tree.sh /app " + $id else . end)
    )' > "$manifest"
xvfb-run --auto-servernum flatpak-builder --user --install-deps-from=flathub \
  --repo=build/flatpak-repo --disable-rofiles-fuse --force-clean --jobs=6 \
  --default-branch=staging --arch=x86_64 --subject="Built from $sha" \
  --state-dir=build/flatpak-state build/flatpak "$manifest"
flatpak build-bundle --arch=x86_64 --runtime-repo=https://flathub.org/repo/flathub.flatpakrepo \
  build/flatpak-repo "$bundle" "$id" staging

flatpak install --user -y --noninteractive "$bundle"
flatpak run --user --env=SDL_VIDEODRIVER=dummy --env=WN_SHOT=1 \
  --env=WN_VAULT_PW=ci-smoke "$id//staging"
root="$HOME/.var/app/$id/data"
test -s "$root/whitenoise-staging/vault.db"
test ! -e "$root/whitenoise"
