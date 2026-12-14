#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"

# 1. Real repository must pass cleanly.
python3 "$HERE/scripts/lint-repo.py" "$HERE"

# 2. Negative fixtures: each mechanical rule must reject violations.
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT

make_base() {
  rm -rf "$fixture/repo"
  mkdir -p "$fixture/repo/app" "$fixture/repo/lang/de/LC_MESSAGES" "$fixture/repo/patches" "$fixture/repo/scripts" "$fixture/repo/tests/app"
  cat >"$fixture/repo/scripts/build.sh" <<'EOF'
MDK_PATCHES=(
  "$HERE/patches/mdk-sample.patch"
)
EOF
  : >"$fixture/repo/patches/mdk-sample.patch"
  cat >"$fixture/repo/scripts/install-tree.sh" <<'EOF'
cp "$HERE/build/wn-image" "$LIB/"
EOF
  printf 'msgid "Save"\nmsgstr "Speichern"\n' >"$fixture/repo/lang/de/LC_MESSAGES/wnl-ui.po"
  printf 'package main\n' >"$fixture/repo/app/clean.odin"
  printf '# Clean doc\n' >"$fixture/repo/README.md"
}

expect_fail() {
  local label="$1" pattern="$2" out
  if out="$(python3 "$HERE/scripts/lint-repo.py" "$fixture/repo" 2>&1)"; then
    echo "FAIL: expected lint-repo.py to reject: $label" >&2
    exit 1
  fi
  if ! grep -q "$pattern" <<<"$out"; then
    echo "FAIL: $label did not match '$pattern'; got:" >&2
    printf '%s\n' "$out" >&2
    exit 1
  fi
}

make_base
python3 "$HERE/scripts/lint-repo.py" "$fixture/repo"

# Copy voice rules
make_base
printf 'package main\nf :: proc() { _ = tr("Done!") }\n' >"$fixture/repo/app/bad.odin"
expect_fail "exclamation in copy" "exclamation point"

make_base
printf 'package main\nf :: proc() { _ = tr("We cannot connect.") }\n' >"$fixture/repo/app/bad.odin"
expect_fail "we voice" "first-person plural"

make_base
printf 'package main\nf :: proc() { _ = tr("Wait — now.") }\n' >"$fixture/repo/app/bad.odin"
expect_fail "em dash in copy" "em dash"

make_base
printf '# Title — subtitle\n' >"$fixture/repo/README.md"
expect_fail "em dash in doc" "em dash"

make_base
printf 'package main\nf :: proc() { _ = tr("Please check your relays.") }\n' >"$fixture/repo/app/bad.odin"
expect_fail "please outside default" "Please try again"

make_base
printf 'package main\nf :: proc() { _ = tr("My relays") }\n' >"$fixture/repo/app/bad.odin"
expect_fail "first-person singular" "first-person singular"

make_base
printf 'package main\nf :: proc() { _ = tr("100%%") }\n' >"$fixture/repo/app/bad.odin"
expect_fail "non-alphabetic tr" "non-alphabetic"

make_base
printf 'package main\nf :: proc() { _ = tr(`raw`) }\n' >"$fixture/repo/app/bad.odin"
expect_fail "raw string tr" "backtick raw strings"

# PO rules
make_base
printf 'msgctxt "ctx"\nmsgid "Save"\nmsgstr "Speichern"\n' >"$fixture/repo/lang/de/LC_MESSAGES/wnl-ui.po"
expect_fail "msgctxt in PO" "msgctxt"

make_base
printf 'msgid "One"\nmsgid_plural "Many"\nmsgstr[0] "Eins"\n' >"$fixture/repo/lang/de/LC_MESSAGES/wnl-ui.po"
expect_fail "msgid_plural in PO" "msgid_plural"

