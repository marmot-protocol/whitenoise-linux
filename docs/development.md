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
