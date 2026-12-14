<sub>MAINTAINERS&ensp;·&ensp;DEVELOPMENT</sub>

# Development

### Reload the code, keep the window, and let the caches remember the rest.

This page covers the `just` commands, the rules tests must follow, and how builds stay fast. Install the git hooks before your first commit.

<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="../assets/docs/development-reload-narrow-dark.svg">
  <source media="(max-width: 600px)" srcset="../assets/docs/development-reload-narrow-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="../assets/docs/development-reload-dark.svg">
  <img alt="What just dev does across a code reload. Kept: the SDL window, the vault unlock, saved settings and drafts. Rebuilt: the UI and the runtime, so transient dialogs and playback reset. The reload waits for active writes, open file pickers, staged attachments and message edits. A failed build leaves the current app running; a change to the C window host or the Rust library restarts the host while the vault stays unlocked." src="../assets/docs/development-reload-light.svg" width="880">
</picture>

## Six commands cover the daily loop

```sh
just                   # list commands
just build             # build
just test              # build, then run the tests
just dev               # rebuild code in-process, keeping the window
just test-reload       # check reload, unlock, and failed-build recovery
just translations      # merge new strings into the catalogs, on a translation branch
```

`just dev [data-dir]` and `just run [data-dir]` accept an optional data directory. The shell implementations live under `scripts/`; CI and packaging call them directly.

## What `just dev` keeps across a reload

`just dev` keeps the SDL window and vault unlock across code reloads. It rebuilds the UI and runtime from saved settings and drafts, so transient dialogs and playback reset.

On Linux, `just dev` uses LLD when available. Set `WN_DEV_OPT='-o:minimal -linker:default'` to use the system linker instead. The unused-import check reports warnings after the new module is ready to load; it does not hold up the reload.

The watcher skips existing build and vendor trees at startup. If a packaging command creates a new tree such as `.flatpak-builder` during the session, its events are ignored, but it can still consume watches. Restart `just dev` to prune it.

- **Reload waits for you.** It holds for active writes and file pickers, and until you send or clear staged attachments and finish message edits.
- **Failed builds change nothing.** The current app keeps running.
- **Native changes restart the host.** Editing the small C window host or the Rust library restarts the host; the vault stays unlocked for the `just dev` session.
- **A lost X display restarts the host.** Restarting the compositor (and Xwayland with it) ends the host; `just dev` starts a new one once the display accepts connections again, with the vault still unlocked.
- **Release builds ignore the dev unlock cache.** Normal release builds do not accept it.

## Tests run the same checks as CI

All tests live under `tests/`; `just test` runs the same checks as CI. For a focused Odin run, use `tests/odin.sh app [odin test flags]` or `tests/odin.sh app/sdlrl`. The runner assembles a temporary package so tests retain access to private symbols.

`tests/odin.sh app` runs the shared suite. `tests/odin.sh app --isolated` adds every test that opens with `test_isolated`, each in a fresh process, up to `WN_BUILD_JOBS` at a time (one per CPU by default). On Linux the test executable links with LLD when the Clang that Odin uses provides it. Pass `-linker=default` for the system linker.

End-to-end testing (a QEMU VM harness, a headless control daemon, and multi-VM messaging scenarios) lives in the separate [`darkmatter-automated-testing`](https://github.com/marmot-protocol/darkmatter-automated-testing) repo, which builds this checkout.

On Linux, the tray needs a StatusNotifier host. Without one, the app starts with its window visible and closing it quits. To check the tray, enable **Close to tray**, close the window, then use the icon to reopen it. Close the window again and choose **Quit** from the tray menu.

## Fixture rules that keep the suite from stalling

- **Release the vault before the home lock.** Vault fixtures must release `g_vault` with `vault_lock()` or `vault_delete()` before releasing `test_home_lock`. The test allocator resets after each test; strings left in the vault let a later worker free them with the wrong allocator.
- **Registries use the runtime allocator.** Theme and font registries outlive individual tests, so fixtures that populate them use `runtime.default_context().allocator`.
- **Take `nendo_test_mutex` first.** Tests that replace `g_ui` take `nendo_test_mutex` before `test_home_lock` when both are needed.
- **Expect, do not fail, under a lock.** Use nonfatal expectations while holding these locks: Odin's `fail_now` skips deferred unlocks and can stall the suite.
- **Mention chips touch the profile caches.** Mention-chip fixtures also populate the global profile caches. Use the runtime allocator and defer `profile_session_clear()` while holding `nendo_test_mutex`.
- **Composer wrapping uses the process heap.** It allocates its cache there without changing the caller's allocator. Mention measurement can queue profile reads; those IDs must stay on the UI heap that frees completed batches.
- **Closed avatar covers stay in layout flow.** That way sidebar mentions retain both the preview's horizontal clip and the chat list's vertical clip. Only a partly open cover floats over its revealed fingerprint.

## Translations go through `tr()`

Use `tr("text")` for UI strings and `tr("%d item", "%d items", count)` for counted labels, then format the returned string with the count. The counted form selects the first catalog entry for one and the second for every other count. A translation pass extracts both entries with `just translations`; a branch that changes code leaves `lang/` alone.

| Language | Singular and plural |
| --- | --- |
| English, Italian, German, Finnish | Distinct entries |
| Japanese, Korean | Same translation for both |

`tr()` does not interpret gettext `Plural-Forms` expressions. Adding a language with other count rules requires extending `tr()`.

## Install the git hooks before your first commit

The hooks are **required**:

```sh
scripts/install-hooks.sh
```

## Daily commands

```sh
just                   # list commands
just build             # build build/{app,smoke}
just stage             # stage dependencies and native helpers
just test              # build, then run the same checks as CI
just lint              # static repository invariants and unused-import checks
just dev [data-dir]    # rebuild code in-process, keeping window and vault unlock
just test-reload       # check reload, unlock, and failed-build recovery
just translations      # merge new strings into lang/*.po on a translation branch
```

Run `just stage` in the same checkout before running focused Odin tests.
Use `tests/odin.sh app -- -tests:<name>` for one app test or
`tests/odin.sh app/sdlrl` for the SDL shim. `tests/odin.sh app --isolated`
also runs each test that uses `test_isolated` in its own process. End-to-end
QEMU tests live in [`darkmatter-automated-testing`](https://github.com/marmot-protocol/darkmatter-automated-testing).

On Linux, testing the system tray requires a StatusNotifier host. Enable
**Close to tray**, close the window, and reopen from the icon. Close the window
again and choose **Quit** from the tray menu.

## `just dev` reload behavior

`just dev` keeps the SDL window and vault unlock (via an inherited anonymous
memory file ignored by release builds) while reloading the Odin shared library.
Reload waits for active writes, file pickers, staged attachments, and active
message edits. Failed builds keep the running app alive. Changes to
`scripts/dev-host.c` or `vendor/mdk`, or a lost X display, restart the host while
keeping the vault unlocked.

On Linux, set `WN_DEV_OPT='-o:minimal -linker:default'` to use the system linker
instead of LLD. The unused-import check reports warnings after the new module is
ready to load.

## Test fixture rules

- **Release the vault before `test_home_lock`.** Call `vault_lock()` or
  `vault_delete()` before releasing `test_home_lock` so vault strings do not
  outlive the test allocator.
- **Registries use the runtime allocator.** Theme, font, and profile caches
  outlive individual tests. Use `runtime.default_context().allocator` and
  `defer profile_session_clear()` while holding `nendo_test_mutex`.
- **Lock order and expectations.** `scripts/lint-repo.py` checks that tests take
  `nendo_test_mutex` before `test_home_lock` and do not call `testing.fail_now`
  under either lock.

## Translations

Mark literals with `tr("...")` or `N_("...")`. Counted labels select the entry at
the call site: `tr(n == 1 ? N_("%d reply") : N_("%d replies"))`. Code branches
leave `lang/*.po` untouched. Run `just translations` on a dedicated branch.
See `app/i18n.odin` and `scripts/update-translations.sh`.

## Dependencies and MDK patches

`DEPS_PIN` pins every third-party commit and download. `scripts/build.sh`
applies `MDK_PATCHES` in order. Validate patch staging with
`bash tests/mdk-patches-test.sh`. Keep `build/cargo/native` and
`build/cross/<target>/cargo` between builds so Cargo reuses unchanged crates.

MDK migrates account databases to schema 257. Older builds cannot open a
migrated database.

## Remotes, PR gate, and CI

Use the canonical ngit remote for contributions and releases:

```sh
git remote set-url origin nostr://cyberguy.fyi/relay.ngit.dev/darkmatter-linux
git fetch origin develop
git switch --track origin/develop
```

GitHub checks the proposal head with the target tree's signing policy. ngit
loads its policy from mirrored `master` and compares the exact proposal head
against the signed target branch. Set `develop` explicitly for daily work.
Omit the target for a release PR to `master`.

To qualify for the static lane, sign every introduced commit with an OpenPGP
key trusted by `packaging/ci/team-signers.asc`. Each commit needs exactly one
nonempty `Local-Checks:` trailer for the checks you ran and one nonempty
`Local-Review:` trailer naming the review you received. Pre-commit and
maintainer review still apply.

If ngit cannot resolve the signed target or exact proposal head, it runs the
full build. Unsigned commits, untrusted signatures, missing policy, and
incomplete history also take the full build path. Changes to
`.github/workflows/`, `.ngit/`, `.githooks/`, `scripts/pr-gate.sh`, or
`packaging/ci/` take that path even if a later commit reverts them. See the
[build and release guide](building.md#where-ci-builds-run) for CI matrices,
nightly staging builds, and releases.

## Observability tokens

Production GitHub release jobs embed write-only `WN_METRICS_WRITE_TOKEN` and
`WN_AUDIT_WRITE_TOKEN` via a mode-0600 `build/observability-tokens.toml`, which CI
removes before artifact or cache uploads. Local and staging builds carry no
write tokens. Tokens remain extractable from published binaries, and uploads
still require the corresponding consent setting. See [timing diagnostics](timings.md)
for `observability.toml` overrides.

## Sidecar themes

Sidecar palettes, title faces, and background artwork are pinned to
`3aaebf9dc7beb9924c6e1f9bc060cecbc1be6f8f`. Run
`bun scripts/render-sidecar-themes.ts` with Chromium installed to regenerate the
embedded 1280x800 backgrounds. Backgrounds crop rather than stretch, and
`font-title` selects a display face separately from body `font`.

For core invariants and architecture conventions, see [`AGENTS.md`](../AGENTS.md).

<sub>[Back to the README](../README.md#further-reading)</sub>
