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
