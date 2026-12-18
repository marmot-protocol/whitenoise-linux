#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'gpgconf --kill gpg-agent; rm -rf "$tmp"' EXIT
export GNUPGHOME="$tmp/gnupg" GITHUB_OUTPUT="$tmp/output" GIT_CONFIG_GLOBAL=/dev/null
export XDG_STATE_HOME="$tmp/state"
source "$root/scripts/native-check.sh"
CI=false WN_TARGET=windows "${native_env[@]}" bash -c '[[ $CI == true && -z $WN_TARGET ]]'
echo 'PASS native profile: CI=true, WN_TARGET empty'
mkdir -m 700 "$GNUPGHOME"
mkdir -p "$tmp/base/scripts" "$tmp/base/packaging/ci"
cp "$root/scripts/"{pr-gate,native-check}.sh "$tmp/base/scripts/"
gpg --batch --passphrase '' --quick-generate-key 'Team <team@example.test>' ed25519 sign 0
gpg --batch --passphrase '' --quick-generate-key 'Outside <outside@example.test>' ed25519 sign 0
gpg --batch --armor --export team@example.test > "$tmp/base/packaging/ci/team-signers.asc"

git init -q -b master "$tmp/repo"
cd "$tmp/repo"
git config user.name Fixture
git config user.email fixture@example.test
git config gpg.format openpgp
git -c commit.gpgsign=false commit -qm Base --allow-empty
base=$(git rev-parse HEAD)
checks=$(native_evidence "$base" "$(git write-tree)")
review='Local-Review: independent code review'

signed() {
  local signer=$1
  shift
  git -c core.hooksPath=/dev/null commit -q --allow-empty -S"$signer@example.test" -m Change "$@"
}

expect_lane() {
  local expected=$1
  : > "$GITHUB_OUTPUT"
  if ! bash "$tmp/base/scripts/pr-gate.sh" "$base" "$(git rev-parse HEAD)" >"$tmp/gate.log" 2>&1 ||
     [[ $(cat "$GITHUB_OUTPUT") != "lane=$expected" ]]; then
    cat "$tmp/gate.log" >&2
    exit 1
  fi
  printf 'PASS %s: %s\n' "$expected" "$2"
}

expect_failure() {
  : > "$GITHUB_OUTPUT"
  if bash "$tmp/base/scripts/pr-gate.sh" "$base" "$(git rev-parse HEAD)" >"$tmp/gate.log" 2>&1; then
    echo 'Trusted commit without unique evidence was accepted' >&2
    exit 1
  fi
  [[ ! -s "$GITHUB_OUTPUT" ]]
  grep -q '^::error::Commit .* needs exactly one' "$tmp/gate.log"
  printf 'PASS rejected: %s\n' "$1"
}

expect_lane build 'empty range'
signed team -m "$checks"$'\n'"$review"
expect_lane static 'current profile and exact revision'
signed team -m "$(native_evidence "$(git rev-parse HEAD)" "$(git write-tree)")"$'\n'"$review"
expect_lane static 'two checked commits'
signed team
expect_failure 'missing trailers'
signed outside
expect_lane build 'mixed signers'

git switch -q --detach "$base"
signed team -m "$checks"$'\n'"$review"$'\nLocal-Review: duplicate'
expect_failure 'duplicate review'

git switch -q --detach "$base"
signed team -m "$checks"$'\n'"$review"$'\n'"$checks"
expect_failure 'duplicate checks'

git switch -q --detach "$base"
signed team -m "Local-Checks: scripts/build.sh test (1s, exit 0)"$'\n'"$review"
expect_lane build 'old check profile'

git switch -q --detach "$base"
printf 'changed after checks\n' >candidate
git add candidate
signed team -m "$checks"$'\n'"$review"
expect_lane build 'tree changed after checks'

git switch -q --detach "$base"
mkdir -p scripts
cp "$root/scripts/native-check.sh" scripts/
git add scripts/native-check.sh
signed team -m "$(native_evidence "$base" "$(git write-tree)")"$'\n'"$review"
expect_lane build 'check profile changed'

git switch -q --detach "$base"
git -c commit.gpgsign=false commit -qm Unsigned --allow-empty
expect_lane build 'unsigned commit'

git switch -q --detach "$base"
mkdir -p packaging/ci
printf 'change\n' > packaging/ci/team-signers.asc
git add packaging/ci/team-signers.asc
signed team -m "$(native_evidence "$base" "$(git write-tree)")"$'\n'"$review"
expect_lane build 'signer policy changed'

git switch -q --detach "$base"
signed team -m "$checks"$'\n'"$review"
git init -q "$tmp/shallow"
git -C "$tmp/shallow" fetch -q --depth 1 "$tmp/repo" HEAD
(cd "$tmp/shallow"; git switch -q --detach FETCH_HEAD; expect_lane build 'shallow history')

git switch -q -c develop "$base"
git -c commit.gpgsign=false commit -qm 'Already on develop' --allow-empty
develop_base=$(git rev-parse HEAD)
git switch -q --detach "$develop_base"
signed team -m "$checks"$'\n'"$review"
(base=$develop_base; expect_lane build 'old parent after rebase')
git switch -q --detach "$develop_base"
printf 'reviewed\n' >candidate
git add candidate
tree=$(git write-tree)
signed team -m "$(native_evidence "$develop_base" "$tree")"$'\n'"$review"
head=$(git rev-parse HEAD)
expect_lane build 'wrong target includes unsigned history'
(base=$develop_base; expect_lane static 'checked develop change')

# A local remote keeps branch movement deterministic and never publishes.
git remote add origin "$tmp/repo"
dispatch() { bash "$root/scripts/dispatch.sh" "$@"; }
refuse() {
  local reason=$1
  shift
  if dispatch "$@" >"$tmp/refusal" 2>&1 || ! grep -Fq "$reason" "$tmp/refusal"; then
    cat "$tmp/refusal" >&2
    echo "Expected refusal: $reason" >&2
    exit 1
  fi
  printf 'PASS rejected: %s\n' "$reason"
}
[[ $(dispatch base) == "$develop_base" ]]
dispatch claim check candidate
dir="$XDG_STATE_HOME/whitenoise-linux/dispatch/check"
echo Change >"$dir/commit-msg"
verdict() {
  printf 'Status: ACK\nBase: %s\nTree: %s\n%s\n' "$1" "$2" "$review" >"$dir/review.md"
}
git switch -q --detach "$base"
verdict "$base" "$tree"
refuse 'restart from current origin/develop' intake check "$PWD"
git switch -q --detach "$develop_base"
refuse 'different base' intake check "$PWD"
verdict "$develop_base" "$tree"
refuse 'different tree' intake check "$PWD"
git restore --source="$head" --staged --worktree candidate
printf 'Tree: %s\n' "$tree" >>"$dir/review.md"
refuse 'different tree' intake check "$PWD"
[[ ! -e $dir/commit && ! -e $dir/check.log ]]

git branch pr/check "$head"
echo "$head" >"$dir/commit"
echo 'Reviewed proposal' >"$dir/body.md"
proposal=$(dispatch send check "$PWD" --dry-run)
[[ $proposal == "ngit send $develop_base..$head --target-branch develop "* ]]
echo 'PASS send dry-run: exact signed commit targeting develop'
git branch -f pr/check "$base"
refuse 'not the checked commit' send check "$PWD" --dry-run
git branch -f pr/check "$head"
git branch -f develop "$head"
refuse 'origin/develop moved' send check "$PWD" --dry-run
(base=$head; git switch -q --detach "$develop_base"; expect_lane build 'target advanced')
printf 'PR gate fixtures passed: signed profile, target, review, tree and send checks\n'
