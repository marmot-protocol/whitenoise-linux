# AGENTS.md

Guidance for AI coding agents working in this repository.

White Noise Linux is an Odin desktop client, laid out by nendo, White Noise's
layout engine (`app/nendo/`), for
[Marmot](https://github.com/marmot-protocol/mdk): MLS group
messaging over Nostr relays. It talks to the Marmot runtime through
`marmot-c`, the same C API the Android, iOS, and macOS apps use.

## Build & run

```sh
just build         # build build/{app,smoke}
just test          # build, then run the app package's tests
just dev           # rebuild and reload in-process, preserving the window
just run           # run against ~/.local/share/whitenoise
```

Arch, Debian/Ubuntu, and Fedora layouts.

Private-use characters in text, including chat messages,
prefer the bundled Nerd Font when it has the glyph. Other characters retain
the selected text stack. Inline glyphs use native text metrics; icon buttons
apply ink-box centering without changing the shared glyph cache.

The production build boots the signed AppImage on Ubuntu 22.04 with Xvfb
and checks the updater separately.

## i18n

User-visible strings go through `tr()` (`app/i18n.odin`), which looks the
English source string up in the gettext catalog for the active locale. The
catalogs in `lang/` (`it`, `de`, `ja`, `ko`, `fi`; `en` is the msgid source) are `#load`ed
at build time and parsed on boot and on locale switch. A missing entry falls
back to English, so an unextracted string is invisible until someone switches
locale.

`scripts/update-translations.sh` extracts the msgids into a temporary
template and merges it into the catalogs. It is `xgettext -L C` over a copy of
`app/*.odin` (Odin is close enough to C for the lexer, once backtick raw
strings are blanked out), and it recognizes two markers:

- `tr("…")`: translated where it is written.
- `N_("…")`: gettext's noop marker, for a string held in a package-level
  table or returned from a copy proc, where some `tr(var)` downstream does the
  lookup. Mark at the literal, translate at the point of use.

UI helpers (`micro_button`, `row_labels`, `tooltip`, …) render the display
string they are given and never call `tr()` on a parameter, so every call
site marks its own copy: `micro_button("Id", tr("Save"))`. A ternary marks
each branch. A counted label picks its msgid at the call site:
`tr(n == 1 ? N_("%d reply") : N_("%d replies"))`. Never pass user text,
paths or symbols (`+`, `100%`, `HTML`) through `tr()`.

Banner messages go through `set_status(ui, text, .Error | .Info)`
(`shell.odin`). The kind is explicit because translated text can't be
inspected for words like "Couldn't".

An error banner closes when you leave the screen that raised it. Closing
the Members panel keeps the banner because the conversation is still open.

In desktop Settings, typing with no text field focused starts a search.
In a narrow window, search opens the results list in place of the section.

**A branch that changes code leaves `lang/` alone.** Mark the string and
stop: it shows in English until the next translation pass. A translation pass
is a branch of its own that touches only `lang/`: run `just translations`,
fill the empty entries and review the fuzzy ones by editing the `.po` files
directly. Two branches that edit the same catalog usually conflict, so keep
only one translation pass open at a time.

The catalogs have no `msgctxt` (`po_parse` ignores it and keys on msgid alone,
first entry winning), and no plural forms.

### Copy voice

One voice for every user-visible string. English source rules:

- **Address the user as "you."** The user's things are "your" ("your relays",
  "your key package"). Descriptive copy never casts the user as "me"/"I". The
  only first-person strings are the established control labels where the user
  names themself as the object of their own click ("Delete for me", "I have an
  nsec"); don't coin new ones.
- **The app never speaks as "we."** No "we can't read them", no "we'll keep
  retrying". Say what is true of the system instead ("no one else can read
  it", "it will retry automatically").
- **Register: plain and calm.** State facts; no marketing flourish, no
  superlatives, no exclamation points.
- **Never use em dashes** in copy or docs. Use a period, comma, or parentheses.
- **Error copy** is "Couldn't ⟨what failed⟩. ⟨recovery⟩." with exactly this
  recovery ladder:
  - `Please try again.` is the default, for transient failures.
  - `Check your relay settings and try again.` only when relay configuration
    genuinely bears on the failure.
  - Input errors name the specific correction as a bare imperative
    ("Double-check it and try again.", "Wait a moment and try again.").
  - "Please" appears only in the bare default clause; an imperative that
    carries content drops it.
- **Casing ladder:** section eyebrows/captions are ALL CAPS ("DESKTOP
  ALERTS"); row titles, buttons, toggles, and menu items are sentence case
  ("Desktop notifications", "Send test"); sublabels and descriptions are full
  sentences ending with a period.

Translations keep one register per language across the whole catalog: `it`
informal *tu*, `de` informal *du*, `ja` polite です／ます form, `ko` formal
합니다체 with noun-form buttons ("저장", "다시 시도"), `fi` informal *sinä*
with imperative buttons ("Tallenna", "Yritä uudelleen"). Don't switch
register per string.

## Conventions

- **Visible feedback within two frames.** Every user action MUST produce a
  visible result within 0 to 2 frames at 60 fps (about 33 ms maximum). The work
  itself does not have to finish in that time. If it takes longer for any
  reason, the UI MUST show a visual indication within that same budget that
  work is happening, and keep its ongoing status visible until completion.
  Match the feedback to the UI element: the start of an animation can be
  enough; a spinner MUST include details of what is happening and a progress
  bar, not just spin without explanation. Show measured progress when known;
  use an explicitly indeterminate bar otherwise. Never invent percentages.
  More than two frames without visible feedback is S L O W. The user WILL
  notice, WILL call it lag, and WILL think White Noise sucks. This is a
  requirement, not optional polish.
- **Data first.** Design the layout of `Ui_State` and how a frame reads it
  before writing procs. Flat arrays and structs, not object graphs.
- **No speculative generality.** No interface with one implementation, no
  config for a constant, no helper that only forwards arguments. A layer earns
  its place at the second call site, not the first.
- **Deliberate corner cuts get a `ponytail:` comment** naming the ceiling and
  the upgrade path (see `sdlrl.odin`'s per-glyph textures for the shape).
- **MDK changes ship as patch files.** When a task needs a change in MDK,
  write it as `patches/mdk-<topic>.patch` against the `mdk-commit` pin and
  add it to `MDK_PATCHES` in `scripts/build.sh`. Never leave the change as
  uncommitted edits in `vendor/mdk`.
- Keep visibility tight: `@(private)` / `@(private = "file")` unless another
  file genuinely needs the symbol.
- Comments explain *what* a block does and *why*, with an example or an ASCII
  diagram where a system needs one. Don't annotate code you didn't touch.
- When committing work that closes ngit issues, add a `fixes nevent1…` trailer per issue (full bech32, one per line). Do not use GitHub `Fixes #N`.

## Commits

Install the hooks once per clone: `scripts/install-hooks.sh`. The pre-commit
hook formats staged Odin files when `odinfmt` is installed and C sources and
headers when `clang-format` is installed, normalizes and validates staged
gettext catalogs, and keeps
`.github/workflows/pr-precommit.yml` byte-identical to its canonical copy at
`.ngit/act/workflows/pr-precommit.yml` (ngit is the primary forge; GitHub
cannot run workflows through symlinks).

Commit messages: imperative subject under 50 characters, capitalized, no
trailing period, a blank line, then a body wrapped at 72 explaining what and
why rather than how.

Open PRs on ngit (`origin`), not on the GitHub mirror. For daily work, push
`pr/<topic>` to `origin` with `-o target-branch=develop`, or use
`ngit send --target-branch develop`. Omit the target option for release PRs
to the default `master` branch. Merge them only after review.

A non-release quick fix can go directly to `master` only if the committer's
Nostr `npub` is Danny's
(`npub1ven4zk8xxw873876gx8y9g9l9fazkye9qnwnglcptgvfwxmygscqsxddfh`)
and Danny explicitly approves that specific push. Each commit must have
fewer than 100 added and deleted lines combined.
