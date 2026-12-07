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
just test              # build, then run the same checks as CI
just lint              # static repository invariants and unused-import checks
just dev [data-dir]    # rebuild code in-process, keeping window and vault unlock
just test-reload       # check reload, unlock, and failed-build recovery
just translations      # merge new strings into lang/*.po on a translation branch
```

Use `tests/odin.sh app -- -tests:<pattern>` or `tests/odin.sh app/sdlrl` for
focused Odin runs, and `tests/odin.sh app --isolated` to include process-isolated
tests (`test_isolated`). On Linux, `just dev` uses LLD (`WN_DEV_OPT='-o:minimal
-linker:default'` switches back to the system linker). End-to-end QEMU/VM tests
live in [`darkmatter-automated-testing`](https://github.com/marmot-protocol/darkmatter-automated-testing).

On Linux, testing the system tray requires a StatusNotifier host: enable **Close
to tray**, close the window, reopen from the icon, then close and pick **Quit**
from the tray menu.

## `just dev` reload behavior

`just dev` keeps the SDL window and vault unlock (via an inherited anonymous
memory file ignored by release builds) while reloading the Odin shared library.
Reload waits for active writes, file pickers, staged attachments, and active
message edits. Failed builds keep the running app alive; changes to
`scripts/dev-host.c`, `vendor/mdk`, or a lost X display restart the host while
keeping the vault unlocked.

## Test fixture rules

- **Release the vault before `test_home_lock`.** Call `vault_lock()` or
  `vault_delete()` before releasing `test_home_lock` so vault strings do not
  outlive the test allocator.
- **Registries use the runtime allocator.** Theme, font, and profile caches
  outlive individual tests; use `runtime.default_context().allocator` and
  `defer profile_session_clear()` while holding `nendo_test_mutex`.
- **Lock order and expectations.** `scripts/lint-repo.py` checks that tests take
  `nendo_test_mutex` before `test_home_lock` and never call `testing.fail_now`
  while holding either lock.

## Translations

Mark literals with `tr("...")` or `N_("...")` (counted forms pick the entry at
the call site: `tr(n == 1 ? N_("%d reply") : N_("%d replies"))`). Code branches
leave `lang/*.po` untouched; translation passes run `just translations` on a
dedicated branch. See `app/i18n.odin` and `scripts/update-translations.sh`.

## Dependencies and MDK patches

`DEPS_PIN` pins every third-party commit and download. `scripts/build.sh`
applies `MDK_PATCHES` in order; validate patch changes with
`bash tests/mdk-patches-test.sh`. Keep `build/cargo/native` and
`build/cross/<target>/cargo` between builds so Cargo reuses unchanged crates.

## Remotes, PR gate, and CI

Use the canonical ngit remote for contributions and releases:

```sh
git remote set-url origin nostr://cyberguy.fyi/relay.ngit.dev/darkmatter-linux
git fetch origin develop
git switch --track origin/develop
```

Signed commits from keys in `packaging/ci/team-signers.asc` carrying nonempty
`Local-Checks:` and `Local-Review:` trailers qualify for the static PR lane
(`scripts/pr-gate.sh`) unless they touch workflow/policy paths. See the
[build and release guide](building.md#where-ci-builds-run) for CI matrices and
releases.

## Observability tokens

Production GitHub release jobs embed write-only `WN_METRICS_WRITE_TOKEN` and
`WN_AUDIT_WRITE_TOKEN` via a mode-0600 `build/observability-tokens.toml` (removed
before artifact/cache uploads). Local and staging builds carry no write tokens.
See [timing diagnostics](timings.md) for `observability.toml` overrides.

## Sidecar themes

Sidecar palettes, title faces, and background artwork are pinned to
`3aaebf9dc7beb9924c6e1f9bc060cecbc1be6f8f`. Run
`bun scripts/render-sidecar-themes.ts` with Chromium installed to regenerate the
embedded 1280x800 backgrounds. Backgrounds crop rather than stretch, and
`font-title` selects a display face separately from body `font`.

For core invariants and architecture conventions, see [`AGENTS.md`](../AGENTS.md).

<sub>[Back to the README](../README.md#further-reading)</sub>
