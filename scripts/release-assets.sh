#!/usr/bin/env bash
# GitHub artifact names and the production manifest are shared by the two workflows.

production_run() {
  local run=$1 sha=$2 record
  [[ "$run" =~ ^[1-9][0-9]*$ ]] || release_die 'Expected a production run ID'
  record=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run/attempts/1") ||
    release_die "Cannot read the first attempt of production run $run"
  jq -er --arg sha "$sha" '
    select(.run_attempt == 1 and .head_sha == $sha and .head_branch == "master" and
      (.event == "push" or .event == "workflow_dispatch") and .path == ".github/workflows/release.yml" and
      .status == "completed" and .conclusion == "success") | .run_attempt' <<< "$record"
}

production_retained() {
  local sha=$1 runs run artifacts
  runs=$(gh api --paginate "repos/$GITHUB_REPOSITORY/actions/workflows/release.yml/runs?head_sha=$sha&branch=master" \
    --jq '.workflow_runs[] | select(.event == "push" or .event == "workflow_dispatch") | .id') ||
    release_die 'Cannot check previous production runs'
  for run in $runs; do
    [[ "$run" != "$GITHUB_RUN_ID" ]] || continue
    artifacts=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$run/artifacts?name=production-manifest") ||
      release_die "Cannot check artifacts for production run $run"
    if jq -e 'any(.artifacts[]; .name == "production-manifest" and .expired == false)' >/dev/null <<< "$artifacts" &&
       production_run "$run" "$sha" >/dev/null; then
      printf '%s\n' "$run"
      return
    fi
  done
}

production_manifest() {
  local dir=$1 sha=$2 version=$3 tag=$4 run=$5 attempt=$6
  jq -es --arg sha "$sha" --arg version "$version" --arg tag "$tag" \
    --arg run "$run" --arg attempt "$attempt" '
    length == 1 and .[0] == {schema:1, commit_sha:$sha, version:$version,
      tag:$tag, run_id:$run, run_attempt:$attempt}' "$dir/release-source.json" >/dev/null ||
    release_die 'Manifest differs from the approved production run'
  sha256sum "$dir/SHA256SUMS.txt" | cut -d' ' -f1
}

production_download() (
  local run=$1 package=$2 dist=$3 work name file asset component
  local groups=(appimage flatpak orchard cross-linux-arm64 cross-linux-amd64
    cross-windows-amd64 cross-openbsd-amd64 cross-darwin-arm64 cross-darwin-amd64)
  local args=()
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  for name in "${groups[@]}"; do args+=(-n "$name"); done
  gh run download "$run" -R "$GITHUB_REPOSITORY" -D "$work" "${args[@]}"
  mkdir -p "$dist"
  shopt -s nullglob dotglob
  for name in "${groups[@]}"; do
    local files=("$work/$name"/*)
    ((${#files[@]} > 0)) || release_die "Missing production artifact: $name"
    for file in "${files[@]}"; do
      asset=${file##*/}
      [[ -s "$file" && -f "$file" && ! -L "$file" && $asset =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] ||
        release_die "Invalid release asset: $asset"
      [[ ! -e "$dist/$asset" ]] || release_die "Duplicate release asset: $asset"
      mv -- "$file" "$dist/$asset"
    done
  done

  cd "$dist"
  local orchard=dev.ipf.whitenoise-linux-x86_64
  local required=("$package-x86_64.AppImage" "$package-x86_64.AppImage.zsync" "$package-x86_64.flatpak"
    "$package-linux-amd64.tar.gz" "$package-linux-arm64.tar.gz" "$package-openbsd-amd64.tar.gz"
    "$package-darwin-amd64.tar.gz" "$package-darwin-arm64.tar.gz" appcast-amd64.xml appcast-arm64.xml
    WhiteNoise-win-Portable.zip WhiteNoise-win-Setup.exe releases.win.json assets.win.json RELEASES
    "WhiteNoise-${package#WhiteNoise-v}-full.nupkg"
    "$orchard.asset.json" "$orchard.manifest.json" "$orchard.oci.tgz")
  for asset in "${required[@]}"; do
    [[ -s "$asset" ]] || release_die "Missing production asset: $asset"
  done
  local components
  components=$(jq -er '
    select(.schema == 2 and (.components | length) == 2) | .components | map(.filename) |
    select((unique | length) == 2 and all(test("^[a-f0-9]{64}$"))) | .[]' "$orchard.asset.json")
  while read -r component; do
    [[ -s "$component" ]] || release_die "Missing Orchard component: $component"
    required+=("$component")
  done <<< "$components"
  local expected
  expected=$(printf '%s\n' "${required[@]}")
  for asset in *; do
    grep -Fxq "$asset" <<< "$expected" || [[ $asset == WhiteNoise-*-delta.nupkg ]] ||
      release_die "Unexpected production asset: $asset"
  done
)

production_sums() (
  cd "$1"
  export LC_ALL=C
  local asset files=()
  for asset in *; do
    if [[ "$asset" != SHA256SUMS.txt ]]; then files+=("$asset"); fi
  done
  sha256sum -- "${files[@]}"
)

production_verify() {
  local dist=$1 checksums=$2 calculated
  calculated=$(production_sums "$dist") || release_die 'Cannot hash the production assets'
  cmp -s "$checksums" - <<< "$calculated" || release_die 'Production package checksums changed after soak'
}
