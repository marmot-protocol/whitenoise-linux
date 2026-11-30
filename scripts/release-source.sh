#!/usr/bin/env bash
# Load from the policy checkout. Read release source as data, not as code.
export GIT_NO_REPLACE_OBJECTS=1

release_die() { echo "$*" >&2; exit 1; }

release_require_approval() {
  local environment=$1
  [[ "$GITHUB_RUN_ATTEMPT" == 1 ]] || release_die 'Dispatch a new run for a fresh production approval'
  gh api "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/approvals" |
    jq -e --arg environment "$environment" '
      any(.[]; .state == "approved" and any(.environments[]; .name == $environment))' >/dev/null ||
    release_die "Configure required reviewers and approve $environment"
}

release_version() {
  local version parsed
  version=$(git show "$1:app/advanced.odin" | sed -n 's/^APP_VERSION :: "\([^"]*\)".*/\1/p') || return
  parsed=$(bash "$policy/version.sh" --parse "$version") || return
  printf '%s\n' "${parsed%% *}"
}

release_candidate() {
  local sha=$1 parents previous version tag date notes
  [[ "$sha" =~ ^[a-f0-9]{40}$ ]] || release_die 'Expected an exact merge SHA'
  parents=$(git show -s --format=%P "$sha")
  [[ "$parents" =~ ^([a-f0-9]{40})\ [a-f0-9]{40}$ ]] || return 0
  previous=$(release_version "${BASH_REMATCH[1]}") || release_die 'Cannot read the first parent version'
  version=$(release_version "$sha") || release_die 'Cannot read the release version'
  [[ "$version" != "$previous" ]] || return 0
  [[ $(printf '%s\n' "$previous" "$version" | LC_ALL=C sort -V | tail -n 1) == "$version" ]] ||
    release_die "Release version must increase from $previous"
  tag=$(bash "$policy/version.sh" --release-tag "$version")
  date=${tag#v}
  git show "$sha:assets/whitenoise-linux.metainfo.xml" |
    grep -F "<release version=\"$version\" date=\"${date//./-}\"" >/dev/null ||
    release_die "AppStream has no entry for $version"
  notes=$(git show "$sha:release-notes/$date.md") || release_die "Missing release notes for $tag"
  [[ "$notes" =~ [^[:space:]] ]] || release_die "Empty release notes for $tag"
  printf '%s %s\n' "$version" "$tag"
}

release_master() {
  local repo=$1 sha=$2
  [[ $(git ls-remote --refs "$repo" refs/heads/master) == "$sha"$'\trefs/heads/master' ]] ||
    release_die "Candidate is not the current master of $repo: $sha"
}

release_require_tag_rules() {
  local api="repos/$GITHUB_REPOSITORY/rulesets" ids id rule
  ids=$(gh api --paginate "$api?targets=tag&includes_parents=false" \
    --jq '.[] | select(.target == "tag" and .enforcement == "active") | .id') ||
    release_die 'Cannot read GitHub tag rulesets'
  for id in $ids; do
    rule=$(gh api "$api/$id") || release_die "Cannot read GitHub tag ruleset $id"
    if jq -e '
      .target == "tag" and .enforcement == "active" and
      (.conditions.ref_name.exclude == []) and
      any(.conditions.ref_name.include[]; . == "refs/tags/v*" or . == "~ALL") and
      ([.rules[].type] | index("update") and index("deletion"))' >/dev/null <<< "$rule"; then
      return
    fi
  done
  release_die 'GitHub needs an active v* tag ruleset restricting updates and deletions'
}

release_remote_tag() {
  local ref=$1 oid=$2
  [[ $(git ls-remote --refs origin "$ref") == "$oid"$'\t'"$ref" ]] ||
    release_die "GitHub tag no longer matches the signed tag: $ref"
}

release_check_latest() {
  local tag=$1 latest current status=0
  latest=$(gh api --include "repos/$GITHUB_REPOSITORY/releases/latest" 2>/dev/null) || status=$?
  if [[ "$latest" == HTTP/*' 404 '* ]]; then return 0; fi
  ((status == 0)) || release_die 'Cannot read GitHub Latest'
  latest=$(awk 'body { print; next } /^\r?$/ { body=1 }' <<< "$latest" | jq -er '.tag_name')
  if [[ "$latest" == "$tag" ]]; then return 0; fi
  current=$latest
  if [[ "$latest" == v*-build.* ]]; then
    current=${latest#v}
    current=$(bash "$policy/version.sh" --release-tag "${current/-build./+}")
  fi
  [[ "$current" =~ ^v[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ && "$tag" > "$current" ]] ||
    release_die "$tag must be later than GitHub Latest ($latest)"
}

release_verify_tag() (
  local tag=$1 sha=$2 run=$3 digest=$4 subject trailers status
  export GNUPGHOME
  GNUPGHOME=$(mktemp -d)
  trap 'gpgconf --kill gpg-agent; rm -rf "$GNUPGHOME"' EXIT
  local ref="refs/tags/$tag"
  [[ $(git cat-file -t "$ref") == tag ]] || release_die "Expected a signed annotated tag: $tag"
  [[ $(git for-each-ref --format='%(*objecttype) %(*objectname) %(tag)' "$ref") == "commit $sha $tag" ]] ||
    release_die 'Tag names a different merge'
  subject=$(git for-each-ref --format='%(contents:subject)' "$ref")
  trailers=$(git for-each-ref --format='%(contents:trailers:unfold)' "$ref")
  [[ "$subject" == 'White Noise release' && "$trailers" == "Production-Run: $run"$'\n'"Checksums-SHA256: $digest" ]] ||
    release_die 'Tag does not authorize this production run and checksum manifest'
  gpg --batch --import "$policy/../packaging/ci/team-signers.asc"
  status=$(git -c gpg.format=openpgp -c gpg.openpgp.program=gpg verify-tag --raw "$ref" 2>&1) ||
    release_die 'Tag is not signed by a trusted team key'
  grep -q '^\[GNUPG:\] VALIDSIG ' <<< "$status" &&
    ! grep -Eq '^\[GNUPG:\] (BADSIG|ERRSIG|EXPSIG|EXPKEYSIG|REVKEYSIG) ' <<< "$status" ||
    release_die 'Invalid release tag signature'
)
