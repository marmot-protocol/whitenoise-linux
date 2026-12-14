#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/scripts"
cp "$HERE/scripts/"{vet-imports,po-clean}.sh "$fixture/scripts/"
cd "$fixture"
git init -q
git config core.hooksPath /dev/null
git config commit.gpgsign false
git config user.name Test
git config user.email test@example.invalid

expect_staged_lint_failure() {
  local log
  if log="$(bash "$HERE/.githooks/pre-commit" 2>&1)" ||
     ! grep -Fq 'README.md:1: em dash in documentation' <<<"$log"; then
    printf 'Expected staged lint to reject the bad README:\n%s\n' "$log" >&2
    exit 1
  fi
}

# Lint the staged bytes, not the working tree or HEAD.
cp "$HERE/scripts/lint-repo.py" scripts/
printf '# Bad — heading\n' > README.md
git add scripts/lint-repo.py README.md
printf '# Clean\n' > README.md
expect_staged_lint_failure       # The same empty-HEAD setup used in CI.
git commit -qm 'Record bad fixture baseline'
git add README.md
printf '# Bad — heading\n' > README.md
bash "$HERE/.githooks/pre-commit" # Both HEAD and the working tree are bad.
git commit -qm 'Record clean fixture baseline'
git add README.md
printf '# Clean\n' > README.md
expect_staged_lint_failure       # Both HEAD and the working tree are clean.
git add README.md

# Spaces in paths, automatic formatting, and the staged blob all agree.
printf 'package main\nvalue::42\n' > 'with space.odin'
odinfmt "$fixture/with space.odin" > expected
git add -- 'with space.odin'
bash "$HERE/.githooks/pre-commit"
cmp expected 'with space.odin'
git show ':with space.odin' > staged
cmp expected staged
git commit -qm Initial

# Partial staging must fail without altering either version.
printf '\nother::1\n' >> 'with space.odin'
git add -- 'with space.odin'
printf '\nunstaged::2\n' >> 'with space.odin'
cp 'with space.odin' working
git show ':with space.odin' > staged
if bash "$HERE/.githooks/pre-commit"; then
  echo 'Hook accepted unstaged Odin edits.' >&2
  exit 1
fi
cmp working 'with space.odin'
git show ':with space.odin' > after
cmp staged after

# Deleted files are never passed to the formatter.
git rm -fq -- 'with space.odin'
bash "$HERE/.githooks/pre-commit"

# C sources and headers use the project style and preserve partial staging.
cp "$HERE/.clang-format" .
for ext in c h; do
  file="with space.$ext"
  printf 'int value(void){return 42;}\n' > "$file"
  clang-format --style=file "$file" > expected
  git add -- "$file"
  bash "$HERE/.githooks/pre-commit"
  cmp expected "$file"
  git show ":$file" > staged
  cmp expected staged
  git commit -qm "Add $ext fixture"

  printf '\nint other = 1;\n' >> "$file"
  git add -- "$file"
  printf '\nint unstaged = 2;\n' >> "$file"
  cp "$file" working
  git show ":$file" > staged
  if bash "$HERE/.githooks/pre-commit"; then
    echo 'Hook accepted unstaged C edits.' >&2
    exit 1
  fi
  cmp working "$file"
  git show ":$file" > after
  cmp staged after

  git rm -fq -- "$file"
  bash "$HERE/.githooks/pre-commit"
done
git commit -qm 'Remove final formatting fixture'

# A valid PO-only commit passes. A mixed commit or a rename across the
# catalog boundary fails specifically at the translation gate.
mkdir -p lang/de/LC_MESSAGES
po=lang/de/LC_MESSAGES/wnl-ui.po
sed -n '1,/^$/p' "$HERE/$po" > "$po"
printf 'msgid "Save"\nmsgstr "Speichern"\n' >> "$po"
git add "$po"
bash "$HERE/.githooks/pre-commit"

expect_translation_rejection() {
  local output
  if output="$(bash "$HERE/.githooks/pre-commit" 2>&1)" ||
     ! grep -Fq 'do not mix lang/*.po updates with non-translation changes' <<<"$output"; then
    printf 'Expected the mixed translation gate to reject the commit:\n%s\n' "$output" >&2
    exit 1
  fi
}

printf '# Notes\n' >> README.md
git add README.md
expect_translation_rejection
git reset -q HEAD -- README.md
git commit -qm 'Add sample catalog'
git mv "$po" catalog.txt
expect_translation_rejection

# Reject GitHub Fixes #N trailers and accept ngit nevent trailers.
printf 'Fix bug\n\nFixes #42\n' > msg
if bash "$HERE/.githooks/commit-msg" msg 2>/dev/null; then
  echo 'commit-msg hook accepted GitHub Fixes #N trailer.' >&2
  exit 1
fi
printf 'Fix bug\n\nfixes nevent1qqs0000000000000000000000000000000000000000000000000000\n' > msg
bash "$HERE/.githooks/commit-msg" msg
rm -f msg

echo 'Pre-commit formatting checks passed.'
