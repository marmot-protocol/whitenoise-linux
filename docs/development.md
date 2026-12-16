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

## Test against your own relay and signer

The app reads these overrides once per process, or once per library reload
under `just dev`. Leave both unset for White Noise's default endpoints and
public-only relay policy.

- `WN_RELAYS` replaces the default and onboarding relay lists and directs
  discovery to those relays. Supply comma-separated `ws://` or `wss://`
  URLs with plain ASCII hostnames or IP literals, without credentials or
  internationalized names. An empty value keeps defaults. A malformed
  entry stops runtime startup and reports its position in the list. Saved
  Settings → Network lists and media endpoints do not change.
- Set `WN_ALLOW_LOOPBACK_RELAYS` to exactly `1` or `true` to allow loopback
  endpoints such as `ws://localhost:10547` and `ws://127.0.0.1:10547`. This
  does not allow LAN, other private, link-local, CGNAT, or plaintext public
  relay connections.

### Run the signer walkthrough on Linux

Use a separate data directory and `XDG_CONFIG_HOME` so the app does not open
your usual vault or settings. Generate a throwaway signer key with
`nak key generate` and use the hex key it prints. A successful bunker
sign-in saves the signer session in the temporary profile.

Run the relay, signer, and app in separate terminals:

```sh
# Terminal 1: start the local relay.
nak serve --port 10547

# Terminal 2: start the signer.
nak bunker --sec <signer-key> ws://localhost:10547

# Terminal 3: start the app with a temporary profile.
d=$(mktemp -d)
XDG_CONFIG_HOME="$d/config" WN_ALLOW_LOOPBACK_RELAYS=1 WN_RELAYS=ws://localhost:10547 just run "$d/data"
```

Paste the `bunker://` URI from terminal 2 into the app. A bunker's
`switch_relays` response is subject to the same relay policy.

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

This points `core.hooksPath` at the tracked `.githooks/` directory and registers the `po-clean` catalog filter, so the same checks CI enforces run locally before you commit. The `pre-commit` hook normalizes and validates staged gettext catalogs (stripping source-line references and the volatile `POT-Creation-Date` header so unrelated line shifts never surface as diffs), and keeps the GitHub mirror of the ngit-ci gate in sync. Needs `gettext`.

In a real emergency you can bypass a single commit with `git commit --no-verify`, but CI runs the same checks, so the bypass only defers them.

## One file pins MDK and every other dependency

To build against a different Marmot revision, edit `mdk-commit` in `DEPS_PIN`; the next `just build` re-checks it out and rebuilds the C bundle. Every pinned third-party revision lives in that one file.

The build applies the patches listed in `scripts/build.sh`.

- **Device groups.** MDK turns on linked devices automatically in eligible chats and names blocking accounts only to active admins. Linux keeps local epoch events so open chat settings refresh after activation. MDK's [Welcome fix](https://github.com/marmot-protocol/mdk/pull/3896) lets invitees join even when a current member's original KeyPackage has expired.
- **Upstream now carries the old patches.** NIP-46 C sessions, Windows portability, OpenBSD sandbox support, SOCKS5 routing, and Markdown timestamps come from upstream MDK.
- **Deployments are explicit.** The app supplies White Noise's deployment services when creating the Marmot client; every C constructor requires a deployment.
- **History uses MDK's replay.** History catch-up uses MDK's ordered replay and account-owned recovery. Partial epoch advances reassess retained unreadable messages after local replay settles, carrying recovery forward without reopening the account. The `retry-convergence` dev command retries convergence for the selected group.
- **MDK places thread messages.** `marmot_send_thread_message` builds the NIP-22 tags from the selected parent. The thread pane groups rows by the projected parent, so nested replies stay under the message they answer.
- **Polls are native.** Poll creation, voting, and tallies use MDK's native poll APIs and timeline projection. `marmot_create_tagged_poll` preserves thread and issue context through native creation. MDK supports poll creation in direct and group conversations, and a multiple-choice vote must retain at least one selection. Poll cards stay compact in wide chats and wrap option labels in narrow panes; checkmarks identify your selections.

MDK migrates account databases to schema 257. Older builds cannot open a migrated database.

<details>
<summary><b>Staging and validating the patch series</b></summary>

Staging recognizes an already-applied prefix of the patch series and applies only the remaining patches. Appending a patch does not require resetting `vendor/mdk`, even when earlier patches overlap. Local edits outside the files touched by the patches are preserved. Conflicting local edits still stop staging.

Validate MDK patch changes by applying the full `MDK_PATCHES` list, in order, to a clean checkout of `mdk-commit`, then checking the already-patched tree. A successful reverse check alone can hide an invalid old-file path.

Run `bash tests/mdk-patches-test.sh` to check fresh staging, reruns, appended overlapping patches, preserved unrelated source edits, and conflicting local edits.

</details>

## Keep the build caches between builds

Keep `build/cargo/native` and `build/cross/<target>/cargo` between builds. Cargo checks MDK's inputs on each build and reuses unchanged crates across MDK pin and patch changes.

<details>
<summary><b>What each cache key covers, and what invalidates it</b></summary>

- **Cargo.** Rust and C/C++ compiler versions, target, and build flags select separate cache directories. `CARGO_TARGET_DIR` selects the native cache root; the build appends its compiler-environment fingerprint.
- **Cross dependencies.** Cross builds also retain the target sysroot, SDL, speech runtime, and vcpkg outputs. Their stamps include the inputs that produced them; changing those inputs rebuilds the affected dependency.
- **CI restores.** GitHub's macOS jobs cache Cargo state, the installed vcpkg prefix, libmpv, and other C dependencies by dependency and toolchain inputs, not by app commit. Cargo still checks its inputs, and the cross build checks the C dependency stamps before reuse.
- **Windows CI.** Production builds save and restore vcpkg binary archives for the Boat SDK and dependency recipe. vcpkg checks each package's ABI before reuse. Packaging, signing, and smoke checks still run.
- **OpenBSD CI.** Production builds reuse MDK sources and Cargo state when the guest SDK matches. A successful cold build saves the cache. Cargo checks the staged source, and every run builds and boots the package. On Boat build failures, the `failure-openbsd-amd64-*` artifact holds the guest console, QEMU output, and available host memory diagnostics.
- **Orchard CI.** GitHub `master` saves the publisher executable by source digest, Rust version, and build recipe. Push jobs reuse it on a cache hit. The Flatpak job still builds the bundle and boots the app from both release formats.
- **Flatpak CI.** The module cache key uses the resolved manifest, the builder version, and the installed runtime commits. Workflow-only edits no longer invalidate it. Only `master` saves the cache, before the app module runs.
- **C/C++ helpers and Odin outputs.** Native and cross builds cache these by input contents, compiler, target, and flags. Output manifests detect missing or corrupted files and reject dangling links.
- **SDK symlinks.** Dangling SDK symlinks contribute their link metadata to input keys; resolving or retargeting them invalidates the cache.
- **SDK headers.** The build streams header paths through the fingerprint check. It still hashes file contents, so an edit invalidates its key even if the modification time stays the same.
- **Native Linux app.** Odin compiles separate LLVM modules at `-o:speed` and links them with LLD. The cache stores the executable. A change to the Marmot archive rebuilds the app, even if no Odin source changed.
- **Odin objects.** Native Linux helpers, OpenBSD builds, and cross builds cache Odin objects separately from linking.
- **Packages.** Linux and Windows package caches cover bundled runtime libraries and archives; release downloads, signing, and update feeds still run when requested.

</details>

## Where the build checks run

For contribution and release commands, use the canonical ngit remote, not
the HTTPS source mirror:

```sh
git remote set-url origin nostr://cyberguy.fyi/relay.ngit.dev/darkmatter-linux
git fetch origin develop
git switch --track origin/develop
```

GitHub checks the proposal head with the target tree's signing policy.
ngit loads its policy from mirrored `master` and compares the exact proposal
head against the repository ref for the PR's signed target. Set `develop`
explicitly for daily work. Omit the target for a release PR to the default
`master` branch. If ngit CI cannot resolve the target or check out the exact
proposal head, it runs the full build.

To use the static lane, sign every commit the proposal introduces with an
OpenPGP key trusted by that policy. Each introduced commit needs
exactly one nonempty `Local-Checks:` trailer listing the checks you ran and
one nonempty `Local-Review:` trailer naming the review you received. CI
checks the trailers, not whether the checks or review happened. Missing,
empty, or duplicate trailers fail the gate on an otherwise eligible proposal.
Pre-commit and maintainer review still apply.

Unsigned commits, untrusted signatures, missing policy, and incomplete
history take the full build path. Changes to `.github/workflows/`, `.ngit/`,
`.githooks/`, `scripts/pr-gate.sh`, or `packaging/ci/` also take that path,
even if a later commit reverts them. The
[GitHub build matrix](building.md#where-ci-builds-run)
runs the native C and Odin suite, the Linux and Windows package boots,
and the OpenBSD filesystem, helper, and startup tests.

GitHub `CI` reads the mirrored `develop` branch for
[nightly staging builds](building.md#download-nightly-staging-builds).
Production CI runs on `master` after a release PR bumps `APP_VERSION`.
See [the release guide](building.md#publish-a-production-release) for build
approval, testing, and publication.

<details>
<summary><b>Test signing keys and build cache keys</b></summary>

- **Signing keys.** The native runner signs temporary Git fixtures with a dedicated CI test key. The MDK patch-staging test generates its own temporary SSH signing key.
- **Bragi.** Bragi's math-helper object is cached per target, including its sources, font, toolchain, and build flags. Unrelated application edits do not rebuild it in a warm build tree.
- **SDK tracking.** Native SDL, Odin overlay, and Odin object keys track SDK headers and versions separately from shared-library contents. OpenBSD's boot-time library reordering invalidates linked executables, not these compiled outputs.

</details>

| `assets/` | Logo, fonts, and the SVG starter-avatar set |

## Design choices to know before you dig in

- **Optimistic rendering.** Sending, reacting, and unreacting apply locally and repaint immediately, then reconcile against Marmot's response. The UI never blocks on the network round-trip.
- **Two upload paths.** Chat attachments go through Marmot's encrypted MIP-04 path, readable only by group members. Profile pictures take the deliberately public Blossom path.
- **Data-driven themes.** Every color, metric, and capability flag comes from a `themes/*.toml` pack. The parser and editor share one token-to-field table in `app/theme.odin`; `app/state.odin` owns the live colors. A new component reads the globals; it never branches on which theme is active. Fullscreen media uses `media-backdrop` and `media-chip-bg` for its backdrop and floating header.
- **Antialiasing stays at the edge.** `app/sdlrl/` blends rounded fills and border arcs over a narrow band measured in output pixels. Straight edges and text keep their own drawing paths.
- **Mesh rendering.** Each worker in `app/stl.odin` takes a checked slice of its vertices or triangles before entering the loop. Fixed-size coordinates avoid calling into Odin's runtime for every scalar index when LLVM compiles the app as separate modules.
- **Standard math.** Motion, decoration and sound synthesis call `core:math` directly, evaluating `f64` phases before narrowing to `f32`. Checkmark strokes use `math.sqrt` with a minimum normalization length of 0.001.

## Sidecar themes are pinned to one commit

Sidecar palettes, title faces, and background artwork are pinned to `3aaebf9dc7beb9924c6e1f9bc060cecbc1be6f8f`. Run `bun scripts/render-sidecar-themes.ts` with Chromium installed to regenerate the embedded 1280×800 background images from the source CSS and SVGs.

- **Backgrounds crop, never stretch.** They keep their aspect ratio and fill the window, centered with excess cropped at the edges.
- **Some browser effects are dropped.** Browser animations and component-surface gradients are not reproduced, and the native text engine does not provide browser OpenType shaping.
- **Two font slots.** `font-title` selects a bundled display face separately from the body `font`.
- **Licences ship with the fonts.** Font licences, source hashes, and conversion details are in `assets/fonts/sidecar/` and installed with the fonts.

For the deeper details, see [`AGENTS.md`](../AGENTS.md).

<sub>[Back to the README](../README.md#further-reading)</sub>
