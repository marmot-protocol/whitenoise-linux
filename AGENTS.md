# AGENTS.md

White Noise Linux is an Odin desktop client for Marmot (MLS group messaging over
Nostr relays), rendered via SDL3 (`app/sdlrl/`) and nendo (`app/nendo/`).

## Commands

Run inside the Nix flake FHS shell when host tools are absent (`nix run . -- <cmd>`):

```sh
just build                        # stage deps + build build/{app,smoke}
just test                         # build + run full C/Odin/lint suite (matches CI)
just lint                         # static repo invariants + unused-import check
just dev                          # hot-reload in-process, keeping window & unlock
just test-reload                  # required after changing reload or shutdown paths
just stage                       # stage deps and helpers before focused tests
tests/odin.sh app -- -tests:<name> # run one Odin test in this checkout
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

## Copy voice & i18n

- Mark every user-visible literal with `tr("...")` at the call site, or `N_("...")`
  in tables/copy procs translated downstream. Counted labels select at the call
  site: `tr(n == 1 ? N_("%d reply") : N_("%d replies"))`. UI helpers never call
  `tr()` on parameters.
- Banner messages use `set_status(ui, text, .Error | .Info)` (`app/shell.odin`).
- **Voice:** plain, calm, factual; address the user as "you"/"your".
- **Error ladder:** `"Couldn't <what failed>. <recovery>."` where recovery is
  `Please try again.` (transient default), `Check your relay settings and try again.`
  (only when relay config bears on it), or a specific bare imperative
  (`Double-check it and try again.`).
- **Casing ladder:** eyebrows ALL CAPS; row titles, buttons, toggles, and menu
  items sentence case; sublabels and descriptions full sentences ending with a
  period.
- Leave `lang/*.po` untouched on code branches. Translation passes run on their
  own branch (`just translations`) keeping one register per locale (`it` *tu*,
  `de` *du*, `ja` です/ます, `ko` 합니다체 with noun buttons, `fi` *sinä* with
  imperative buttons).

## Test fixtures

- Use `runtime.default_context().allocator` for theme, font, and profile caches,
  and `defer profile_session_clear()` while holding `nendo_test_mutex`.
- Write deterministic state/layout tests; avoid wall-clock threshold assertions.

## Git & PR workflow

- Install hooks once per clone: `scripts/install-hooks.sh`.
- Commits: imperative subject under 50 chars, capitalized, no trailing period.
  Leave a blank line before the body, which explains what and why, wrapped at
  72 columns. Keep each commit under 100 added and deleted lines combined.
  Add one `fixes nevent1...` trailer with the full bech32 ID per closed issue.
- Open PRs on ngit (`origin`), not the GitHub mirror: push `pr/<topic>` with
  `-o target-branch=develop` (or omit for release PRs to `master`).
  Merge only after review.
- Direct non-release quick fixes to `master` (< 100 changed lines) require Danny's
  Nostr `npub` (`npub1ven4zk8xxw873876gx8y9g9l9fazkye9qnwnglcptgvfwxmygscqsxddfh`)
  and explicit approval for that push.
