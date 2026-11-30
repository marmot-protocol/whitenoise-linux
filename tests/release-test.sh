#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
export GNUPGHOME="$tmp/gnupg"
trap 'gpgconf --kill gpg-agent; rm -rf "$tmp"' EXIT
mkdir -m 700 "$GNUPGHOME"
policy="$tmp/policy/scripts"
mkdir -p "$policy" "$policy/../packaging/ci"
cp "$root/scripts/"{version,release-source,release-assets}.sh "$policy/"
. "$policy/release-source.sh"
. "$policy/release-assets.sh"
gpg --batch --passphrase '' --quick-generate-key 'Release fixture <release@example.test>' ed25519 sign 0
gpg --batch --armor --export release@example.test > "$policy/../packaging/ci/team-signers.asc"

expect_failure() {
  if ("$@"); then
    printf 'Unexpected success: %s\n' "$*" >&2
    exit 1
  fi
}

git init -q -b master "$tmp/source"
cd "$tmp/source"
git config user.name Fixture
git config user.email release@example.test
git config user.signingkey release@example.test
git config gpg.format openpgp
git config commit.gpgsign false
git remote add origin .
mkdir app assets release-notes
printf 'APP_VERSION :: "2026.11.25+1"\n' > app/advanced.odin
git add app
git commit -qm Base

merge_version() {
  local version=$1 date=$2 notes=$3
  git switch -qc topic
  printf 'APP_VERSION :: "%s" // embedded version\n' "$version" > app/advanced.odin
  printf '    <release version="%s" date="%s"/>\n' "$version" "${date//./-}" > assets/whitenoise-linux.metainfo.xml
  if [[ -n "$notes" ]]; then printf '%s\n' "$notes" > "release-notes/$date.md"; fi
  git add app assets release-notes
  git commit -qm "Prepare $version"
  git switch -q master
  git merge -q --no-ff --no-edit topic
  git branch -qd topic
}

tag=v2026.12.05
merge_version 2026.12.5+1 2026.12.05 'Release changes'
first=$(git rev-parse HEAD)
[[ $(release_candidate "$first") == "2026.12.5+1 $tag" ]]
merge_version 2026.12.5+2 2026.12.05 'Include the soak fix'
second=$(git rev-parse HEAD)
[[ $(release_candidate "$second") == "2026.12.5+2 $tag" ]]
[[ -z $(release_candidate "$(git rev-parse "$second^2")") ]]
release_master . "$second"
expect_failure release_master . "$first"

mkdir "$tmp/assets"
assets="$tmp/assets"
printf 'soaked package' > "$assets/WhiteNoise-v2026.12.5-build.2-x86_64.AppImage"
jq -n --arg sha "$second" --arg tag "$tag" \
  '{schema:1, commit_sha:$sha, version:"2026.12.5+2", tag:$tag, run_id:"42", run_attempt:"1"}' \
  > "$assets/release-source.json"
production_sums "$assets" > "$assets/SHA256SUMS.txt"
digest=$(production_manifest "$assets" "$second" 2026.12.5+2 "$tag" 42 1)
expect_failure production_manifest "$assets" "$first" 2026.12.5+1 "$tag" 42 1
expect_failure production_manifest "$assets" "$second" 2026.12.5+2 "$tag" 42 2

git tag -s -m 'White Noise release' -m "Production-Run: 42"$'\n'"Checksums-SHA256: $digest" "$tag" "$second"
release_verify_tag "$tag" "$second" 42 "$digest"
tag_oid=$(git rev-parse "refs/tags/$tag")
release_remote_tag "refs/tags/$tag" "$tag_oid"
expect_failure release_verify_tag "$tag" "$first" 42 "$digest"
expect_failure release_verify_tag "$tag" "$second" 43 "$digest"
expect_failure release_verify_tag "$tag" "$second" 42 "${digest:1}0"
git tag --no-sign -f "$tag" "$first"
expect_failure release_remote_tag "refs/tags/$tag" "$tag_oid"
(GITHUB_RUN_ATTEMPT=2; expect_failure release_require_approval wn-production-build)
production_verify "$assets" "$assets/SHA256SUMS.txt"
printf 'rebuilt package' > "$assets/WhiteNoise-v2026.12.5-build.2-x86_64.AppImage"
expect_failure production_verify "$assets" "$assets/SHA256SUMS.txt"

merge_version 2026.12.6+1 2026.12.06 ''
expect_failure release_candidate "$(git rev-parse HEAD)"
printf 'Production release fixtures passed\n'
