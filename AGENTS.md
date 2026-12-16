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

`scripts/lint-repo.py` and `.githooks/` mechanically enforce copy-voice prohibitions,
i18n/PO rules, no theme-identity branching, C/helper/MDK-patch boundaries, worker
`reload_allocator()` usage, and test-fixture lock rules.

For `WN_RELAYS` and `WN_ALLOW_LOOPBACK_RELAYS`, see
[testing against a local relay and signer](docs/development.md#test-against-your-own-relay-and-signer).

## Architecture & design judgment

- **Data first, flat immediate mode.** `app/state.odin` owns `Ui_State` and live
  theme globals (`BG`, `TEXT`, `ACCENT`, ...). Panes are flat procs that read
  `Ui_State` and lay out with `nendo.box` / `nendo.text`. No widget objects, no
  retained view tree, no observer graph.
- **No speculative generality.** No single-impl interfaces, no config for a constant,
  no forwarding wrappers. Add a layer at the second call site.
- **Tight visibility & rationale.** Mark internal symbols `@(private)` or
  `@(private = "file")`. Tag deliberate corner cuts with `ponytail:` naming the
  ceiling and upgrade path.
- **Data-driven themes.** Read theme globals; if no token covers a need, add a
  field to `Theme_Pack` (`app/theme.odin`) and set it in packs rather than
  special-casing a theme.
- **Runtime assets & MDK patches.** New runtime data files go under `res_dir()`
  (`app/paths.odin`) and `scripts/install-tree.sh`. Helpers go in `lib/`, never
  `share/`. Changes to `vendor/mdk` must be committed as `patches/mdk-*.patch`
  listed in `MDK_PATCHES` (`scripts/build.sh`).
- **SVG isolation.** Link `svg-decoder/`'s resvg archive only into
  `build/wn-image`. See [the image helper boundary](docs/security.md#which-helper-parses-what).

## Two-frame UI feedback contract

- Every user action MUST produce visible feedback within 0 to 2 frames at 60 fps
  (at most 33 ms). Longer work does not need to finish in that budget, but MUST
  enter a visible pending state before expensive work and stay visibly pending
  until completion, failure, or cancellation.
- Move blocking I/O, network calls, decoding, database work, and Marmot calls to
  workers (see `app/workers.odin` and `app/*_worker.odin`). Use
  `reload_allocator()` unless the worker uses a job's captured allocator to
  transfer ownership. Deliver results at frame boundaries via `*_drain` and
  join workers on shutdown or reload via `*_stop`.
- Match feedback to the element. Any spinner MUST pair activity details with a
  progress bar (measured when known, explicitly indeterminate otherwise). Never
  show a bare spinner, never invent percentages, and never imply success before
  completion. Guard against stale worker results overwriting a newer action or
  closed view.
