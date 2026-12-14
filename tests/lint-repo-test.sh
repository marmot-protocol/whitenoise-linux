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

# Theme identity rule
make_base
printf 'package main\nf :: proc() { if theme_packs[0].name == "Dark" {} }\n' >"$fixture/repo/app/chatpane.odin"
expect_fail "theme identity branch" "branching on theme identity"

make_base
printf 'package main\nf :: proc() { if ui.theme == 2 {} }\n' >"$fixture/repo/app/chatpane.odin"
expect_fail "theme index branch" "branching on theme index"

# Architecture & packaging boundaries
make_base
printf 'package main\nforeign import lib "system:poppler"\n' >"$fixture/repo/app/bad.odin"
expect_fail "forbidden foreign import" "forbidden foreign import"

make_base
printf 'package main\nf :: proc() { _ = helper_path("wn-missing") }\n' >"$fixture/repo/app/bad.odin"
expect_fail "uninstalled helper" "not installed by scripts/install-tree.sh"

make_base
printf 'package main\nf :: proc() { _ = helper_path("wn-math") }\n' >"$fixture/repo/app/bad.odin"
printf '# wn-math is packaged beside the Bragi license\n' >>"$fixture/repo/scripts/install-tree.sh"
expect_fail "helper mentioned but not installed" "not installed by scripts/install-tree.sh"
printf 'cp "$HERE/build/wn-math" "$RES/"\n' >>"$fixture/repo/scripts/install-tree.sh"
expect_fail "helper installed to resources" 'helper binary copied into \$RES'
printf 'cp "$HERE/build/wn-image" \\\n  "$HERE/build/wn-math" "$LIB/"\n' >"$fixture/repo/scripts/install-tree.sh"
python3 "$HERE/scripts/lint-repo.py" "$fixture/repo"

make_base
: >"$fixture/repo/patches/mdk-unlisted.patch"
expect_fail "unlisted MDK patch" "missing from MDK_PATCHES"

# Worker reload_allocator rule
make_base
cat >"$fixture/repo/app/bad_worker.odin" <<'EOF'
package main
bg :: proc(t: ^thread.Thread) {
	do_work()
}
start :: proc() {
	_ = thread.create(bg)
}
EOF
expect_fail "worker missing reload_allocator" "reload_allocator"

make_base
cat >"$fixture/repo/app/bad_worker.odin" <<'EOF'
package main
bg :: proc(t: ^thread.Thread) {
	context.allocator = context.temp_allocator
}
start :: proc() {
	_ = thread.create(
		bg,
	)
}
EOF
expect_fail "multiline worker with wrong allocator" "worker proc 'bg'"

# Test fixture rules
make_base
cat >"$fixture/repo/tests/app/bad_test.odin" <<'EOF'
package main
@(test)
bad :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	testing.fail_now(t, "boom")
}
EOF
expect_fail "fail_now under lock" "testing.fail_now"

make_base
cat >"$fixture/repo/tests/app/order_test.odin" <<'EOF'
package main
@(test)
bad_order :: proc(t: ^testing.T) {
	sync.lock(&test_home_lock)
	sync.lock(&nendo_test_mutex)
}
EOF
expect_fail "wrong mutex order" "test_home_lock before nendo_test_mutex"

make_base
mkdir -p "$fixture/repo/.ngit"
printf '# Repo — notes\n' >"$fixture/repo/.ngit/README.md"
expect_fail "em dash in .ngit/README.md" "em dash"

make_base
cat >"$fixture/repo/tests/app/home_race_test.odin" <<'EOF'
package main
@(test)
bad_home :: proc(t: ^testing.T) {
	data_home = "/tmp/x"
}
EOF
expect_fail "unguarded data_home mutation" "mutates data_home"

make_base
cat >"$fixture/repo/tests/app/vault_leak_test.odin" <<'EOF'
package main
@(test)
bad_vault :: proc(t: ^testing.T) {
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	vault_create("pw")
}
EOF
expect_fail "vault not locked before home unlock" "without releasing it"

make_base
cat >"$fixture/repo/tests/app/vault_reopen_test.odin" <<'EOF'
package main
@(test)
bad_reopen :: proc(t: ^testing.T) {
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	vault_open("first")
	vault_lock()
	vault_open("second")
}
EOF
expect_fail "vault reopened without final cleanup" "without releasing it"
reopen="$fixture/repo/tests/app/vault_reopen_test.odin"
sed '/defer sync.unlock/a\
	defer {vault_lock()}
' "$reopen" >"$reopen.new"
mv "$reopen.new" "$reopen"
python3 "$HERE/scripts/lint-repo.py" "$fixture/repo"

make_base
cat >"$fixture/repo/tests/app/vault_reopen_test.odin" <<'EOF'
package main
@(test)
bad_nested_cleanup :: proc(t: ^testing.T) {
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	{
		vault_open("first")
		defer vault_lock()
	}
	vault_open("second")
}
EOF
expect_fail "vault reopened after an inner cleanup ran" "without releasing it"

make_base
cat >"$fixture/repo/tests/app/chmod_test.odin" <<'EOF'
package main
@(test)
bad_chmod :: proc(t: ^testing.T) {
	_ = os.chmod("/tmp/x", os.perm(0o500))
}
EOF
expect_fail "root-unsafe os.chmod in test" "os.chmod"

echo "Repository invariant lint tests passed."
