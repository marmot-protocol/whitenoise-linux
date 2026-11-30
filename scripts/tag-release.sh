#!/usr/bin/env bash
set -euo pipefail
policy=$(cd "$(dirname "$0")" && pwd)
. "$policy/release-source.sh"
. "$policy/release-assets.sh"

[[ $# == 2 && "$1" =~ ^v[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ && "$2" =~ ^[1-9][0-9]*$ ]] ||
  release_die 'Usage: just tag-release vYYYY.MM.DD <production-run-id>'
tag=$1 run=$2 ref="refs/tags/$1"
export GITHUB_REPOSITORY=marmot-protocol/whitenoise-linux
ngit=nostr://cyberguy.fyi/relay.ngit.dev/darkmatter-linux
mirror="https://github.com/$GITHUB_REPOSITORY.git"
cd "$policy/.."
[[ $(git remote get-url --push origin) == "$ngit" && $(git remote get-url origin) == "$ngit" ]] ||
  release_die 'origin must point to the canonical ngit repository'

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git fetch --no-tags origin refs/heads/master
sha=$(git rev-parse FETCH_HEAD)
release_master "$mirror" "$sha"
candidate=$(release_candidate "$sha")
read -r version date_tag <<< "$candidate"
[[ "$tag" == "$date_tag" ]] || release_die "Current master is not a release merge for $tag"
attempt=$(production_run "$run" "$sha") || release_die 'Run is not a successful production build of current master'
gh run download "$run" -R "$GITHUB_REPOSITORY" -n production-manifest -D "$tmp"
digest=$(production_manifest "$tmp" "$sha" "$version" "$tag" "$run" "$attempt")
release_check_latest "$tag"
release_require_tag_rules

# A failed push or dispatch can be retried without minting another tag object.
if ! git show-ref --verify --quiet "$ref"; then
  for remote in origin "$mirror"; do
    advertised=$(git ls-remote --refs "$remote" "$ref")
    if [[ -n "$advertised" ]]; then
      git fetch --no-tags "$remote" "$ref:$ref"
      break
    fi
  done
fi
if ! git show-ref --verify --quiet "$ref"; then
  git -c gpg.format=openpgp tag -s -m 'White Noise release' \
    -m "Production-Run: $run"$'\n'"Checksums-SHA256: $digest" "$tag" "$sha"
fi
release_verify_tag "$tag" "$sha" "$run" "$digest"
release_master origin "$sha"
release_master "$mirror" "$sha"
git push --no-follow-tags origin "$ref:$ref"
expected=$(git rev-parse "$ref")$'\t'"$ref"
advertised=$(git ls-remote --refs "$mirror" "$ref")
if [[ -z "$advertised" ]]; then
  git -c credential.helper= -c 'credential.helper=!gh auth git-credential' \
    push --no-follow-tags "$mirror" "$ref:$ref"
  advertised=$(git ls-remote --refs "$mirror" "$ref")
fi
[[ "$advertised" == "$expected" ]] || release_die 'GitHub and ngit tags differ'
gh workflow run promote.yml --ref master -R "$GITHUB_REPOSITORY" -f tag="$tag" -f run_id="$run"
printf 'Queued publication for %s (run %s).\n' "$tag" "$run"
