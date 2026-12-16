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


