#!/usr/bin/env bash
set -euo pipefail
policy=$(cd "$(dirname "$0")" && pwd)
. "$policy/release-source.sh"
. "$policy/release-assets.sh"

[[ $# == 2 && "$1" =~ ^v[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ && "$2" =~ ^[1-9][0-9]*$ ]] ||
  release_die 'Usage: release-publish.sh vYYYY.MM.DD <production-run-id>'
tag=$1 run=$2 ref="refs/tags/$1"
release_require_approval wn-production-publish
git fetch --no-tags origin "$ref:$ref"
expected=$(git rev-parse "$ref")
sha=$(git rev-parse "$ref^{commit}")
release_master origin "$sha"
candidate=$(release_candidate "$sha")
read -r version date_tag <<< "$candidate"
[[ "$tag" == "$date_tag" ]] || release_die 'Tag does not name a versioned master merge for this date'
attempt=$(production_run "$run" "$sha") || release_die 'Not a successful production run for the tagged merge'

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
dist="$work/assets"
manifest="$work/manifest"
gh run download "$run" -R "$GITHUB_REPOSITORY" -n production-manifest -D "$manifest"
digest=$(production_manifest "$manifest" "$sha" "$version" "$tag" "$run" "$attempt")
release_verify_tag "$tag" "$sha" "$run" "$digest"
release_check_latest "$tag"
production_download "$run" "WhiteNoise-v${version/+/-build.}" "$dist"
cp "$manifest/release-source.json" "$dist/"
production_verify "$dist" "$manifest/SHA256SUMS.txt"
cp "$manifest/SHA256SUMS.txt" "$dist/"
git show "$sha:release-notes/${tag#v}.md" > "$work/notes.md"
expected_assets=$(awk '{print $1, $2}' "$manifest/SHA256SUMS.txt" | jq -nRc --arg digest "$digest" '
  [inputs | split(" ") | {name:.[1], digest:("sha256:" + .[0])}] +
  [{name:"SHA256SUMS.txt", digest:("sha256:" + $digest)}] | sort_by(.name)')

api="repos/$GITHUB_REPOSITORY/releases"
release_remote_tag "$ref" "$expected"
release=$(gh api --paginate --slurp "$api?per_page=100" | jq -ce --arg tag "$tag" '
  [.[][] | select(.tag_name == $tag)] | select(length <= 1)')
if [[ "$release" == '[]' ]]; then
  gh release create "$tag" --verify-tag --draft --prerelease --latest=false \
    --title "White Noise ${version%+*}" --notes-file "$work/notes.md" -R "$GITHUB_REPOSITORY"
  id=$(gh release view "$tag" -R "$GITHUB_REPOSITORY" --json databaseId --jq .databaseId)
  release=$(gh api "$api/$id")
else
  release=$(jq -ce '.[0]' <<< "$release")
fi
id=$(jq -er --arg tag "$tag" 'select(.tag_name == $tag) | .id | numbers' <<< "$release")
if jq -e '.draft == true' >/dev/null <<< "$release"; then
  jq -e '.author.id == 41898282 and .author.login == "github-actions[bot]"' >/dev/null <<< "$release" ||
    release_die 'Refusing to modify a draft not owned by release CI'
  gh release upload "$tag" "$dist"/* --clobber -R "$GITHUB_REPOSITORY"
fi
release=$(gh api "$api/$id")
verify_assets() {
  jq -e --arg tag "$tag" --argjson id "$id" --argjson expected "$expected_assets" '
    .tag_name == $tag and .id == $id and
      ([.assets[] | {name,digest}] | sort_by(.name)) == $expected' >/dev/null <<< "$1" ||
    release_die 'GitHub release tag or assets differ from the approved candidate'
}
verify_assets "$release"

identifier=darkmatter-linux
repo=nostr://npub1ven4zk8xxw873876gx8y9g9l9fazkye9qnwnglcptgvfwxmygscqsxddfh/relay.ngit.dev/$identifier
roster=$(ngit --repo "$repo" repo --json)
maintainers=$(jq -er --arg d "$identifier" '
  select(.is_nostr_repo == true and .identifier == $d and .health.status == "ok") |
  .confirmed_maintainers[] | select(test("^npub1[0-9a-z]{58}$"))' <<< "$roster")
authors=$(while IFS= read -r npub; do nak decode "$npub" || exit; done <<< "$maintainers" | jq -Rcs '
  split("\n") | map(select(length > 0)) | select(length > 0 and all(test("^[a-f0-9]{64}$")))')
# ls-remote can fall back to a Git replica with no signed state.
state=$(jq -nc --arg d "$identifier" --argjson authors "$authors" \
    '{kinds:[30618], "#d":[$d], authors:$authors}' |
  timeout 40 nak req wss://relay.ngit.dev wss://relay.cyberguy.fyi wss://gitnostr.com |
  jq -ces --arg d "$identifier" --argjson authors "$authors" '
    map(select(.kind == 30618 and (.pubkey as $p | $authors | index($p) != null) and
      [.tags[] | select(.[0] == "d") | .[1]] == [$d])) |
    sort_by(-.created_at, .id) | .[0]') || release_die 'Cannot read signed ngit state'
nak verify <<< "$state" || release_die 'Invalid ngit state signature'
jq -e --arg ref "$ref" --arg oid "$expected" --arg sha "$sha" \
  '[.tags[] | select(.[0] == $ref)] == [[$ref, $oid]] and
    [.tags[] | select(.[0] == "refs/heads/master")] == [["refs/heads/master", $sha]]' >/dev/null <<< "$state" ||
  release_die "Signed ngit state does not authorize this tag on current master"
advertised=$(git ls-remote --refs "$repo" "$ref")
[[ "$advertised" == "$expected"$'\t'"$ref" ]] || release_die "ngit does not advertise the identical tag: $tag"

release_master origin "$sha"
release_check_latest "$tag"
release_require_tag_rules
release_remote_tag "$ref" "$expected"
if jq -e '.draft == true' >/dev/null <<< "$release"; then
  release=$(gh api -X PATCH "$api/$id" -f tag_name="$tag" -F draft=false -F prerelease=true -f make_latest=false)
fi
jq -e '.draft == false and .immutable == true' >/dev/null <<< "$release" ||
  release_die 'GitHub did not make the release immutable'
verify_assets "$release"
release_remote_tag "$ref" "$expected"
if jq -e '.prerelease == true' >/dev/null <<< "$release"; then
  gh api -X PATCH "$api/$id" -F prerelease=false -f make_latest=true >/dev/null
fi
latest=$(gh api "$api/latest")
jq -e --argjson id "$id" '.id == $id and .immutable and (.draft or .prerelease | not)' >/dev/null <<< "$latest" ||
  release_die 'GitHub Latest is not the approved release'
verify_assets "$latest"
printf 'Published %s from Production run %s.\n' "$tag" "$run"
