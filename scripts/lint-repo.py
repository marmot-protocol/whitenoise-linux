#!/usr/bin/env python3
"""Repository invariant linter for White Noise Linux.

Replaces prose rules that used to live in AGENTS.md and docs/development.md
with fast, deterministic static checks run by CI, `just lint`, `just test`,
and `.githooks/pre-commit`.

Exit 0 when clean, 1 when any invariant is violated.
"""

from __future__ import annotations

import re
import shlex
import sys
from pathlib import Path

ROOT = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent

# Established first-person UI control labels (allowlisted; do not coin new ones).
FIRST_PERSON_ALLOWLIST = {
    "Delete for me",
    "This wasn't me",
    "This was me, don't link",
    "I have an nsec",
}
FIRST_PERSON_ALLOWLIST_FILES = {
    "app/settings_preview.odin",  # sample chat dialogue in theme preview
    "app/agent_connectors.odin",  # first-person prompts copied by the user into an AI agent
}

# Files that legitimately own theme selection, parsing, editing, or previews.
THEME_MANAGEMENT_FILES = {
    "theme.odin",
    "system_theme.odin",
    "settings.odin",
    "settings_appearance.odin",
    "settings_pages.odin",
    "theme_gallery.odin",
    "themeedit.odin",
    "palette.odin",
    "settings_home.odin",
}

# Zero-allocation worker procs that intentionally do not touch context.allocator.
WORKER_ALLOC_ALLOWLIST = {
    ("app/webembed.odin", "web_watch"),
    ("app/stl.odin", "work"),
}

# These workers allocate or free objects handed across threads. They use
# the exact allocator captured by the caller, not an arbitrary allocator.
WORKER_JOB_ALLOCATORS = {
    ("app/emoji_mix.odin", "gemoji_worker"),
    ("app/pdf.odin", "pdf_flip_worker"),
    ("app/photo_crop.odin", "photo_crop_worker"),
    ("app/preview.odin", "preview_pdf_worker"),
    ("app/preview.odin", "preview_load_worker"),
    ("app/preview.odin", "clipboard_copy_worker"),
}

# Parser libraries that must stay inside isolated wn-* helper processes, never app/.
FORBIDDEN_APP_FOREIGN_LIBS = (
    "ufbx",
    "cgltf",
    "bragi",
    "libarchive",
    "system:archive",
    "poppler",
    "marmot",
)

TR_LITERAL_RE = re.compile(r'\b(tr|N_)\(\s*"((?:[^"\\]|\\.)*)"\s*,?\s*\)', re.S)
TR_RAW_RE = re.compile(r"\b(tr|N_)\(\s*`")
WE_VOICE_RE = re.compile(r"\b(we|we're|we'll|we've|our|us)\b", re.I)
PLEASE_RE = re.compile(r"\bplease\b", re.I)
FIRST_PERSON_RE = re.compile(r"\b(I|I'm|I've|I'll|[Mm]y|[Mm]e|[Mm]ine)\b")
ASCII_ALPHA_RE = re.compile(r"[A-Za-z]")


def strip_odin_comments(src: str) -> str:
    """Replace // line comments with spaces while preserving line numbers and strings."""
    out: list[str] = []
    i, n = 0, len(src)
    in_str = False
    in_raw = False
    while i < n:
        c = src[i]
        if in_raw:
            out.append(c)
            if c == "`":
                in_raw = False
            i += 1
        elif in_str:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(src[i + 1])
                i += 2
            else:
                if c == '"':
                    in_str = False
                i += 1
        else:
            if c == '"':
                in_str = True
                out.append(c)
                i += 1
            elif c == "`":
                in_raw = True
                out.append(c)
                i += 1
            elif c == "/" and i + 1 < n and src[i + 1] == "/":
                while i < n and src[i] != "\n":
                    out.append(" ")
                    i += 1
            else:
                out.append(c)
                i += 1
    return "".join(out)


def rel(path: Path) -> str:
    return path.relative_to(ROOT).as_posix()


def check_copy_and_i18n(errors: list[str]) -> None:
    app_dir = ROOT / "app"
    if app_dir.is_dir():
        for path in sorted(app_dir.glob("*.odin")):
            rpath = rel(path)
            src = strip_odin_comments(path.read_text(encoding="utf-8", errors="replace"))

            for m in TR_RAW_RE.finditer(src):
                line = src[: m.start()].count("\n") + 1
                errors.append(
                    f"{rpath}:{line}: {m.group(1)}() must not use backtick raw strings "
                    "(scripts/update-translations.sh blanks raw strings before xgettext)."
                )

            for m in TR_LITERAL_RE.finditer(src):
                line = src[: m.start()].count("\n") + 1
                fn, literal = m.group(1), m.group(2)

                if "\u2014" in literal or "\\u2014" in literal:
                    errors.append(
                        f"{rpath}:{line}: em dash in {fn}() copy; use a period, comma, or parentheses."
                    )
                if "!" in literal:
                    errors.append(
                        f"{rpath}:{line}: exclamation point in {fn}() copy ({literal!r}); keep copy plain and calm."
                    )
                if WE_VOICE_RE.search(literal):
                    errors.append(
                        f"{rpath}:{line}: first-person plural ('we'/'our'/'us') in {fn}() copy ({literal!r})."
                    )
                if PLEASE_RE.search(literal) and "Please try again." not in literal:
                    errors.append(
                        f"{rpath}:{line}: 'Please' in {fn}() copy outside 'Please try again.' ({literal!r})."
                    )
                if (
                    rpath not in FIRST_PERSON_ALLOWLIST_FILES
                    and literal not in FIRST_PERSON_ALLOWLIST
                    and FIRST_PERSON_RE.search(literal)
                ):
                    errors.append(
                        f"{rpath}:{line}: first-person singular in {fn}() copy ({literal!r}); address the user as 'you'."
                    )
                if not ASCII_ALPHA_RE.search(literal):
                    errors.append(
                        f"{rpath}:{line}: non-alphabetic string passed to {fn}() ({literal!r}); do not translate bare symbols or numbers."
                    )

    # Docs must not contain em dashes either.
    doc_candidates: list[Path] = []
    for name in ("AGENTS.md", "README.md", ".ngit/README.md"):
        p = ROOT / name
        if p.is_file():
            doc_candidates.append(p)
    for pattern in ("docs/*.md", ".agents/skills/*/SKILL.md"):
        doc_candidates.extend(sorted(ROOT.glob(pattern)))

    for path in doc_candidates:
        text = path.read_text(encoding="utf-8", errors="replace")
        for idx, line_text in enumerate(text.splitlines(), 1):
            if "\u2014" in line_text:
                errors.append(
                    f"{rel(path)}:{idx}: em dash in documentation; use a period, comma, or parentheses."
                )

    # PO catalogs must not use msgctxt or msgid_plural (po_parse ignores them).
    lang_dir = ROOT / "lang"
    if lang_dir.is_dir():
        for po in sorted(lang_dir.glob("*/LC_MESSAGES/wnl-ui.po")):
            rpath = rel(po)
            for idx, line_text in enumerate(po.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
                if line_text.startswith("msgctxt "):
                    errors.append(f"{rpath}:{idx}: msgctxt is unsupported by app/i18n.odin:po_parse.")
                elif line_text.startswith("msgid_plural "):
                    errors.append(f"{rpath}:{idx}: msgid_plural is unsupported by app/i18n.odin:po_parse.")


def check_theme_identity(errors: list[str]) -> None:
    app_dir = ROOT / "app"
    if not app_dir.is_dir():
        return
    for path in sorted(app_dir.glob("*.odin")):
        if path.name in THEME_MANAGEMENT_FILES:
            continue
        rpath = rel(path)
        src = strip_odin_comments(path.read_text(encoding="utf-8", errors="replace"))
        for idx, line in enumerate(src.splitlines(), 1):
            if re.search(
                r"(theme_packs\[[^\]]+\]\.(name|mode|slug)|pack\.(name|mode|slug))\s*[!=]=",
                line,
            ):
                if path.name == "main.odin" and "pack.mode == tt" in line:
                    continue
                errors.append(
                    f"{rpath}:{idx}: branching on theme identity ({line.strip()}); read theme globals or add a Theme_Pack token."
                )
            if re.search(r"\bui\.theme\s*[!=]=\s*[0-9]+", line):
                errors.append(
                    f"{rpath}:{idx}: branching on theme index ({line.strip()}); read theme globals or add a Theme_Pack token."
                )


def check_architecture_boundaries(errors: list[str]) -> None:
    app_dir = ROOT / "app"
    if app_dir.is_dir():
        for path in sorted(app_dir.rglob("*.odin")):
            rpath = rel(path)
            src = strip_odin_comments(path.read_text(encoding="utf-8", errors="replace"))
            for m in re.finditer(r"foreign\s+import\b[^\n]+", src):
                stmt = m.group(0)
                line = src[: m.start()].count("\n") + 1
                for lib in FORBIDDEN_APP_FOREIGN_LIBS:
                    if lib in stmt:
                        errors.append(
                            f"{rpath}:{line}: forbidden foreign import '{lib}' in app/ ({stmt.strip()}); keep isolated in marmot/ or a wn-* helper."
                        )

    # Every helper_path("wn-*") in app/ must be installed into $LIB by scripts/install-tree.sh.
    install_tree = ROOT / "scripts/install-tree.sh"
    if app_dir.is_dir() and install_tree.is_file():
        install_src = install_tree.read_text(encoding="utf-8", errors="replace")
        install_code = re.sub(r"(?m)^[ \t]*#.*$", "", install_src)
        helpers = set()
        for cp in re.finditer(r"(?:^|;|\bthen\b)[ \t]*cp[ \t]+((?:\\\n|[^;\n])+)", install_code, re.M):
            args = shlex.split(cp.group(1).replace("\\\n", ""), comments=True)
            if len(args) < 2:
                continue
            destination = args[-1]
            for source in args[:-1]:
                match = re.fullmatch(r"\$HERE/build/(wn-[a-z0-9-]+)", source)
                if not match:
                    continue
                helper = match.group(1)
                if destination in ("$LIB", "$LIB/", "$LIB/" + helper):
                    helpers.add(helper)
                elif destination == "$RES" or destination.startswith("$RES/"):
                    idx = install_code.count("\n", 0, cp.start()) + 1
                    errors.append(
                        f"scripts/install-tree.sh:{idx}: helper binary copied into $RES (share/); helpers belong in $LIB."
                    )
        for path in sorted(app_dir.rglob("*.odin")):
            rpath = rel(path)
            src = strip_odin_comments(path.read_text(encoding="utf-8", errors="replace"))
            for m in re.finditer(r'helper_path\(\s*"(wn-[^"]+)"\s*\)', src):
                helper = m.group(1)
                line = src[: m.start()].count("\n") + 1
                if helper not in helpers:
                    errors.append(
                        f"{rpath}:{line}: helper_path({helper!r}) is not installed by scripts/install-tree.sh."
                    )

    # Every patches/mdk-*.patch must match MDK_PATCHES in scripts/build.sh.
    patches_dir = ROOT / "patches"
    build_sh = ROOT / "scripts/build.sh"
    if patches_dir.is_dir() and build_sh.is_file():
        disk_patches = sorted(p.name for p in patches_dir.glob("mdk-*.patch"))
        build_src = build_sh.read_text(encoding="utf-8", errors="replace")
        listed_patches = re.findall(r'patches/(mdk-[^"\s]+\.patch)', build_src)
        for p in sorted(set(disk_patches) - set(listed_patches)):
            errors.append(f"patches/{p}: patch exists on disk but is missing from MDK_PATCHES in scripts/build.sh.")
        for p in sorted(set(listed_patches) - set(disk_patches)):
            errors.append(f"scripts/build.sh: MDK_PATCHES references missing file patches/{p}.")


def mask_odin_literals(src: str) -> str:
    return re.sub(
        r"""//[^\n]*|/\*.*?\*/|`[^`]*`|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'""",
        lambda m: re.sub(r"[^\n]", " ", m.group()),
        src,
        flags=re.S,
    )


GROUP_TOKENS = re.compile(r"[\[\]{}()]")
GROUP_PAIRS = {"(": ")", "[": "]", "{": "}"}


def group_end(src: str, opening: int) -> int:
    stack = [GROUP_PAIRS[src[opening]]]
    for token in GROUP_TOKENS.finditer(src, opening + 1):
        symbol = token.group()
        if symbol in GROUP_PAIRS:
            stack.append(GROUP_PAIRS[symbol])
        elif symbol == stack[-1]:
            stack.pop()
            if not stack:
                return token.start()
    return len(src)


def argument_parts(src: str) -> list[str]:
    parts = []
    first = i = 0
    while i < len(src):
        if src[i] in "([{":
            i = group_end(src, i)
        elif src[i] == ",":
            parts.append(src[first:i].strip())
            first = i + 1
        i += 1
    if tail := src[first:].strip():
        parts.append(tail)
    return parts


def check_worker_allocators(errors: list[str]) -> None:
    app_dir = ROOT / "app"
    if not app_dir.is_dir():
        return

    proc_bodies: dict[str, tuple[str, str]] = {}
    file_sources: dict[Path, str] = {}
    for path in sorted(app_dir.glob("*.odin")):
        src = mask_odin_literals(path.read_text(encoding="utf-8", errors="replace"))
        file_sources[path] = src
        for m in re.finditer(r"(?m)^([A-Za-z_][A-Za-z0-9_]*)\s*::\s*proc\b[^{]*\{", src):
            opening = m.end() - 1
            proc_bodies[m.group(1)] = (rel(path), src[m.end():group_end(src, opening)])

    assignment = re.compile(r"\bcontext\.allocator\s*=\s*reload_allocator\s*\(\s*\)")
    job_assignment = re.compile(r"\bcontext\.allocator\s*=\s*job\.allocator\b")
    for path, src in file_sources.items():
        rpath = rel(path)
        for m in re.finditer(r"\bthread\.create(?:_and_start(?P<poly>_with_poly_data)?)?\s*\(", src):
            opening = m.end() - 1
            args = argument_parts(src[m.end():group_end(src, opening)])
            arg = args[1 if m["poly"] else 0]
            line = src.count("\n", 0, m.start()) + 1
            if re.match(r"proc\s*\(", arg):
                if not assignment.search(arg):
                    errors.append(
                        f"{rpath}:{line}: inline worker thread must set context.allocator = reload_allocator()."
                    )
                continue
            for name in re.findall(r"\b[A-Za-z_][A-Za-z0-9_]*\b", arg):
                if name not in proc_bodies:
                    continue
                def_path, body = proc_bodies[name]
                if (rpath, name) in WORKER_ALLOC_ALLOWLIST or (def_path, name) in WORKER_ALLOC_ALLOWLIST:
                    continue
                if (def_path, name) in WORKER_JOB_ALLOCATORS and job_assignment.search(body):
                    continue
                if not assignment.search(body):
                    errors.append(
                        f"{rpath}:{line}: worker proc '{name}' ({def_path}) must set context.allocator = reload_allocator()."
                    )


def brace_scope(src: str, position: int) -> int | None:
    scopes = []
    for token in GROUP_TOKENS.finditer(src, 0, position):
        if token.group() == "{":
            scopes.append(token.start())
        elif token.group() == "}":
            scopes.pop()
    return scopes[-1] if scopes else None


def vault_released_under_home_lock(src: str) -> bool:
    unlocks = list(re.finditer(r"(?:(defer)\s+)?\w+\.unlock\s*\(\s*&test_home_lock\s*\)", src))
    deferred_unlock = next((m for m in unlocks if m[1]), None)
    if direct_unlock := next((m for m in unlocks if not m[1]), None):
        src = src[:direct_unlock.start()]
        deferred_unlock = None  # Deferred cleanup runs after an explicit unlock.

    cleanup = r"\bvault_(?:lock|delete)\s*\("
    unlock_scope = brace_scope(src, deferred_unlock.start()) if deferred_unlock else None
    deferred = []
    for m in re.finditer(r"\bdefer\s+(?=\{|vault_(?:lock|delete)\s*\()", src):
        start = m.end()
        end = group_end(src, start) if src[start] == "{" else src.find(")", start)
        if re.search(cleanup, src[start:end]):
            if (
                deferred_unlock
                and m.start() > deferred_unlock.start()
                and brace_scope(src, m.start()) == unlock_scope
            ):
                return True  # Same scope, so LIFO closes the vault before releasing the home lock.
            deferred.append((m.start(), end))

    opened = False
    for m in re.finditer(r"\bvault_(open|create|unlock|lock|delete)\s*\(", src):
        if not any(start <= m.start() < end for start, end in deferred):
            opened = m[1] in ("open", "create", "unlock")
    return not opened


def check_test_fixtures(errors: list[str]) -> None:
    tests_dir = ROOT / "tests/app"
    if not tests_dir.is_dir():
        return
    for path in sorted(tests_dir.glob("*.odin")):
        rpath = rel(path)
        src = mask_odin_literals(path.read_text(encoding="utf-8", errors="replace"))
        if ("nendo_test_mutex" in src or "test_home_lock" in src) and "testing.fail_now" in src:
            errors.append(
                f"{rpath}: testing.fail_now skips deferred unlocks and stalls the test suite; use testing.expect instead."
            )
        if path.name != "vault_test.odin" and "os.chmod(" in src:
            errors.append(
                f"{rpath}: os.chmod() is bypassed when CI runs as root; trigger failures without chmod (e.g. an obstructing file)."
            )
        chunks = re.split(r"(?m)^@(?:test|\(test\))", src)
        for chunk in chunks[1:]:
            proc_m = re.search(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*::\s*proc", chunk)
            pname = proc_m.group(1) if proc_m else "<test>"
            n_idx = chunk.find("nendo_test_mutex")
            h_idx = chunk.find("test_home_lock")
            if n_idx != -1 and h_idx != -1 and h_idx < n_idx:
                errors.append(
                    f"{rpath}: test '{pname}' locks test_home_lock before nendo_test_mutex; always take nendo_test_mutex first."
                )
            if re.search(r"\bdata_home\s*=", chunk) and not any(
                guard in chunk
                for guard in ("test_home_lock", "test_isolated(", "#config(ODIN_TEST_NAMES", "#config(WN_PERF")
            ):
                errors.append(
                    f"{rpath}: test '{pname}' mutates data_home without holding test_home_lock or isolating the process."
                )
            if h_idx != -1 and not vault_released_under_home_lock(chunk):
                errors.append(
                    f"{rpath}: test '{pname}' opens g_vault under test_home_lock without releasing it (vault_lock/vault_delete) before unlocking."
                )


def main() -> int:
    errors: list[str] = []
    check_copy_and_i18n(errors)
    check_theme_identity(errors)
    check_architecture_boundaries(errors)
    check_worker_allocators(errors)
    check_test_fixtures(errors)

    if errors:
        for err in errors:
            print(f"lint-repo: {err}", file=sys.stderr)
        print(f"lint-repo: {len(errors)} violation(s) found.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
