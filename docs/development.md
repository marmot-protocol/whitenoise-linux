<sub>MAINTAINERS&ensp;·&ensp;DEVELOPMENT</sub>

# Development

### Reload the code, keep the window, and let the caches remember the rest.

Install the git hooks once per clone before your first commit:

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
just run [data-dir]    # launch the app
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

# Terminal 2: replace <signer-key> with the generated hex key.
nak bunker --sec '<signer-key>' ws://localhost:10547

# Terminal 3: start the app with a temporary profile.
d=$(mktemp -d)
XDG_CONFIG_HOME="$d/config" WN_ALLOW_LOOPBACK_RELAYS=1 WN_RELAYS=ws://localhost:10547 just run "$d/data"
```

Paste the `bunker://` URI from terminal 2 into the app. A bunker's
`switch_relays` response is subject to the same relay policy.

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

`svg-decoder/` has its own `Cargo.lock` and uses MDK's pinned Rust toolchain
to build `libwn_svg.a` for `build/wn-image`. Stage `vendor/fonts` before
building the archive so it can embed the Liberation faces.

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
