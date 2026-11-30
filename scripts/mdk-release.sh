#!/usr/bin/env bash
set -euo pipefail

channel=${1:?Expected rc or stable}
pin=${2:?Expected MDK source SHA}
[[ $pin =~ ^[0-9a-f]{40}$ ]] || { echo 'Invalid MDK commit pin' >&2; exit 1; }
case "$channel" in
  rc) suffix='-rc[.][1-9][0-9]*'; prerelease=true ;;
  stable) suffix=''; prerelease=false ;;
  *) echo 'Expected rc or stable' >&2; exit 2 ;;
esac
repo=marmot-protocol/mdk
version=$(git ls-remote --tags "https://github.com/$repo.git" 'refs/tags/marmotc-v*' |
  awk -v pin="$pin" -v version="^[0-9]+[.][0-9]+[.][0-9]+$suffix\$" '$1 == pin {
    sub(/\^\{\}$/, "", $2)
    sub(/^refs\/tags\/marmotc-v/, "", $2)
    if ($2 ~ version) print $2
  }' | LC_ALL=C sort -Vu | tail -n 1)
if [[ -z "$version" ]]; then
  echo "MDK pin $pin has no published $channel tag. Update DEPS_PIN to a published $channel commit." >&2
  exit 1
fi
tag="marmotc-v$version"
gh api "repos/$repo/releases/tags/$tag" | jq -e --arg tag "$tag" --argjson rc "$prerelease" '
  .tag_name == $tag and .draft == false and .immutable == true and .prerelease == $rc' >/dev/null || {
    echo "Cannot verify immutable MDK release $tag. Check that the pin is still published." >&2
    exit 1
  }
if [[ "$channel" == rc ]]; then
  curl -fsSL "https://raw.githubusercontent.com/$repo/refs/heads/rc-meta/rc/releases/$version.json" |
    jq -e --arg pin "$pin" --arg tag "$tag" --arg version "$version" '
      .source_sha == $pin and .version == $version and .tracks.marmotc.tag == $tag' >/dev/null
fi
printf '%s\n' "$version"
