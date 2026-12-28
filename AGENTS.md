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

The recipes use the shell implementations under `scripts/`, also called
directly by CI and packaging.

MDK enables device groups in every build. Once an account joins a device
group, open its data directory only with builds that support device groups.

`just build` stages everything the build needs and skips each step when its
output is already present, so only the first run is slow:

- `vendor/mdk` cloned at `mdk-commit` from `DEPS_PIN`. Cargo builds the
  patched `marmot-c` static archive. `just test` uses MDK's pinned `cbindgen`
  to generate the header for the ABI layout test.
- `vendor/ufbx` at its pinned commit; `ufbx.c`,
  `app/fbx_shim.c` and `app/fbx_helper.c` build the isolated `build/wn-fbx`
  parser and animation helper. `model-decoder/` builds `build/wn-mesh` for
  STL, OBJ, GLB and G-code. Neither parser library is linked into the UI.
  `nes-decoder/` builds `build/wn-nes`, the NES emulator session behind
  the player modal (`app/nes.odin`).
- `svg-decoder/`, a Rust crate around resvg with its own `Cargo.lock`,
  builds `libwn_svg.a` with MDK's pinned toolchain. It is linked only into
  `build/wn-image`, which draws SVG attachments with the text, math, symbol
  and Devanagari faces embedded from `vendor/fonts`, so fonts are staged
  before it builds.
- `vendor/emoji/{noto,twemoji,openmoji}`, the three 128x128 PNG sets the user
  picks between in Appearance, come from the `emoji-bundle-file` pin.
  `scripts/build-emoji.sh` verifies and extracts the zstd archive, including
  the catalog, pixel packs and licenses. Normal builds do not rasterize SVGs
  or compile an emoji packer. Maintainers run `scripts/emoji-bundle.sh` to
  regenerate it from the upstream pins with librsvg 2.62.3, cairo 1.18.4
  and Odin's STB headers, upload it to the `deps` release, then update the
  bundle pin. `scripts/emoji-source.sh` retains the source recipe: lowercase
  hex filenames with VS16 dropped, OpenMoji extras in
  `vendor/emoji/openmoji-extras.tsv`, licenses in `vendor/emoji-licenses`,
  and the search catalog from the pinned emojis crate.
- `vendor/common-passwords.txt` and its MIT license from SecLists, pinned by
  `seclists-passwords-file` in `DEPS_PIN`. The Odin password-strength check
  embeds the corpus with `#load`; there is no runtime file lookup or network
  request.
- `vendor/bragi` at its pinned commit, licensed under GPL-3.0. The Odin
  `math-decoder/` package imports `vendor/bragi/capi`, compiling its exported
  C API into `build/wn-math` with the helper. `app/math_shim.cpp` replays
  Bragi drawing commands through Cairo and is archived into `build/libwnmath.a`,
  linked only into that helper. There is no separate Bragi archive or CMake build.
  The helper embeds `vendor/bragi/res/tex-gyre/texgyredejavu-math.clm2` and
  exchanges bounded source/RGBA messages with `app/math.odin`. The UI does
  not link Bragi.
- An `ODIN_ROOT` overlay at `build/odin-root`, but **only** when the installed
  Odin is missing `vendor/stb/lib/stb_truetype.a` or `vendor/cgltf/lib/cgltf.a`
  (the Linux release tarball is; `sdlrl` needs stb truetype and image, the
  mesh helper needs cgltf), and always on OpenBSD. The overlay symlinks the
  real install and swaps in writable `vendor/stb` and `vendor/cgltf` copies it
  can run `build_stb.sh` and `build_cgltf.sh` in. On OpenBSD it also points
  the cgltf binding at the built archive, which it names for Linux only.
  OpenBSD also builds the pinned SDL statically with `NO_SHARED_MEMORY`,
  points the SDL bindings at that archive, and patches Odin's executable
  probe to use `access(X_OK)` rather than a read-opening `O_EXEC` substitute.
  Its futex waits read `errno` as a 32-bit C int.

`DEPS_PIN` holds every third-party input, one per line: each git checkout as
`<name>-commit = <sha>`, each download as `<name>-file = <sha256> <url>`.
`scripts/fetch.sh <name>` downloads a `-file` pin to `vendor/downloads/<name>`
and reuses a file already there with the pinned digest, which is how packagers
build offline. Bumping a pin is a one-line edit; `just build` re-checks out and
rebuilds on the next run. Emoji source pin changes also require regenerating
the bundle and updating `emoji-bundle-file`.

OpenBSD runs only from a root-owned, non-group/other-writable installation
with protected ancestry. `scripts/openbsd-build.sh` stages one as root, then
runs capability tests and dummy/Xvfb package smokes as the invoking user.
For local runs, install with
`doas bash scripts/install-tree.sh /usr/local/whitenoise whitenoise` and run
`/usr/local/whitenoise/bin/whitenoise` as your normal user.
Direct unprivileged `build/app` runs are rejected.

The OpenBSD main process keeps networking, desktop access and the data,
settings and Downloads roots, but no `exec` promise. Start both brokers
before SDL or workers: `helper_broker.c` freezes helper paths/arguments and
`tool_broker.c` confines file dialogs. Link OpenBSD app
and package-private tests with `--wrap=execve` and
`--exclude-libs=libmarmot_c.a`; the latter keeps bundled OpenSSL symbols out of
system LibreSSL callers. Stop workers and SDL before the brokers, then remove
the private runtime home through `wn_main_sandbox_cleanup()`.
Cache kernel-version metadata before confinement too: Odin's BSD version
query uses `KERN_OSREVISION`, which pledge forbids.
`wn-math` parses UTF-8 directly and embeds its font, without locale initialization
or runtime font files. Keep untrusted TeX parsing after the empty unveil tree is locked.

Odin has no incremental compilation, so a full app build is the unit of work
(~3s at `-o:minimal`, which is what `just dev` uses; release builds use
`-o:speed` for the STL orbit path). `just dev` builds the Odin app as a shared
library. `scripts/dev-host.c` owns the SDL window and renderer across reloads.
The app joins its workers, closes external handles, and releases its tracked heap before
unloading. UI state is rebuilt from saved settings and drafts. The Rust C
library stays loaded separately because its thread-local destructors retain
code. Only host or Rust-library changes require a new process. Unlock is kept
in an inherited anonymous memory file for the lifetime of `just dev`.

Run `just test-reload` after changing reload or shutdown behavior.
Workers must use `reload_allocator()` and be joined before the module returns.
Native file-dialog callbacks go through the host trampoline; it prevents an
unload until the callback has returned. `just stage` prepares dependencies
and helpers without compiling the release executables.

**Testing:** All tests live under `tests/`. `tests/odin.sh app` assembles a
temporary package with the app and `tests/app/*_test.odin`, preserving private
access. Use `tests/odin.sh app/sdlrl` for the SDL shim. Extra Odin test flags
can follow the package name. `just test` runs the same checks as CI. End-to-end
testing lives in a separate repo, `darkmatter-automated-testing` (the `dmvm`
QEMU harness and multi-VM scenarios). The `WN_TEST_*` env vars in `main.odin`
drive the app into a given state for screenshots and harness runs.

### Runtime env

| Variable | Effect |
| --- | --- |
| `WN_VAULT_PW` | Unlocks (or creates) the vault without the gate. For the harness. |
| `WN_SHOT` / `WN_SHOT_FRAME` | Capture `wn-odin-shot.png` after N frames, then exit. |
| `WN_TEST_*` | Drive a specific pane/action on boot; see `main.odin`. |
| `WN_DEBUG_INPUT` | Log input events. |
| `WN_STRICT_UI` | Print a backtrace for each distinct stack that calls the Marmot runtime from the UI thread during the frame loop. Build with `-debug` for symbolized frames. |
| `WN_TEST_TOUCH` | Treat the display as a touch screen (headless phone runs). devctl's `ftap`, `fhold` and `fdrag` then drive real touch events. |
| `WN_TEST_LINK` | Raise the external-link guard on a URL at frame 12. |
| `WN_TEST_UPDATE_FEED` | Windows: point the Velopack updater at a local feed directory instead of GitHub releases (`updater.odin`). |
| `WN_WS_DEBUG` | Log the websocket handshake behind nevent cards (`ws_shim.c`). |
| `WN_RELAYS` | Dev/test: replace default, onboarding, and discovery indexer relays with a comma-separated list (`pages.odin`). Media endpoints keep the White Noise presets. |
| `WN_ALLOW_LOOPBACK_RELAYS` | Dev/test: let the runtime dial loopback relays. LAN, private, link-local, CGNAT, and plaintext public hosts stay blocked. |

The data dir is the app's first argument, defaulting to
`~/.local/share/whitenoise`. It holds `vault.db`, the media cache, and
the offline queue. UI prefs are a separate JSON blob at
`$XDG_CONFIG_HOME/whitenoise/settings.json`.

### System dependencies

Odin dev-2026-12 (the upstream release binary, pinned in
`packaging/ci/Containerfile`), a C and
C++ compiler, CMake, a Rust toolchain for `marmot-c` and `svg-decoder`, and
`zstd` to stage the emoji bundle. `rsvg-convert` is only needed to regenerate
that bundle.
Then SDL3 plus
`libarchive` (`archive.c`), `libmpv` (`mpv.odin`), `poppler-glib` + `glib` +
`gobject` + `fontconfig` (`pdf.c`), `cairo` (`pdf.c`, `math.odin`) and `libcurl`
(`ws_shim.c`, HTTP requests and Nostr WebSockets). Archive and PDF parsing run in the
packaged `wn-archive` and `wn-pdf` helpers, not in the UI process.

## Architecture

```
 SDL3  ←──  app/sdlrl/  ←──  app/renderer.odin  ←──  nendo layout (app/*.odin)
                                                          │
                                                    app/state.odin  (Ui_State)
                                                          │
                                              app/workers.odin  (worker threads)
                                                          │
                                                   marmot/marmot.odin
                                                          │
                                            marmot-c  →  the Marmot runtime
```

- **`marmot/marmot.odin`** is the entire binding layer: a `foreign import` of
  the `marmot-c` staticlib plus Odin-shaped wrappers. Nothing else in the tree
  touches C.
- **`app/state.odin`** owns `Ui_State`, the single struct every pane reads and
  writes, plus the live theme color globals. There is no per-feature state
  container and no observer graph; a frame reads the struct and lays out from
  it.
- **`app/workers.odin`** keeps the UI thread off blocking Marmot calls: a live
  subscription worker feeds updates into a queue that the UI thread drains at
  a frame boundary, and each send runs on its own short-lived thread. Anything
  that can block belongs on a worker.
- **`app/nendo/`** is nendo, White Noise's layout engine. An element is
  `if nendo.box(nendo.id("Row", i))({width = nendo.grow(), direction = .Column,
  gap = 8, color = BG}) {...}`; the declaration is curried so `nendo.hovered()`
  inside it sees the element being declared. `clip = {y = true, scroll = true}`
  applies the container's scroll position; `nendo.text(s, {font, size, color})`
  adds text; `nendo.end` returns `[]nendo.Render_Command`. A box with a
  stable id and `transition = layout_motion()` (`app/anim.odin`) glides to
  a new position over the theme's `transition-dur` when a reorder or
  reflow moves it; scrolling, resizes and `anim_snap_all` land it at once.
  The inbox and archived rows, folder headers and the toast use it. Change
  layout behavior there, not in callers. `tests/app/nendo_test.odin` covers
  its hash map reuse, scroll targeting and layout motion.
- **`app/sdlrl/`** is an SDL3 shim with a raylib-shaped API (window, input,
  clipboard, screenshots, IME, and a stb_truetype text engine with a CJK
  fallback stack). It exists because the app was written against raylib
  first, and raylib has no IME text input and no dynamic glyph baking.
  `renderer.odin` draws nendo's render commands through it.
  `app/sdlrl/targets.odin` owns off-screen compositing targets, nested view
  restoration, and the modal blur chain.
- **Panes are flat procs.** `chatpane.odin`, `panes.odin`, `settings_pages.odin`
  and friends each build their part of the layout tree directly from `Ui_State`.
  Follow that: no widget objects, no retained view tree.

Shell widths are logical pixels after `UI_ZOOM`. The default 1024x700 window
must show the chat list beside a compact conversation unless you collapse it.
Navigation and profile account lists scroll without raising the shell's
minimum height. Pages clip and scroll above the status bar; floating page
decorations inherit that clip. Appearance zoom changes keep `ZoomChoices`
visible after reflow through the deferred settings scroll.
`tests/app/shell_test.odin` exercises these boundaries through `build_layout`,
including the status bar, at default, short, and zoomed window sizes.

Login and account creation refresh relay health before showing the account,
discarding snapshots from before its relays were installed. Initialized,
pending, and connecting relays show CONNECTING; an empty or disconnected
pool after setup shows OFFLINE.

Create an account prepares an in-memory key and shows the generated
"Adjective Animal" name and picture before creating the account. Back discards
the draft without saving the key or sending anything for the account. Create
and publish sets up the account, uploads the previewed picture to Blossom, and
publishes the chosen name and available picture URL as kind-0. Continue lands
on the account after showing which steps were confirmed. If setup fails, Try
again keeps the same key and profile. `WN_TEST_CREATE` skips the review and
result cards and publishes the generated name.

Sign out keeps a local key in the vault and its chats on disk.
`accounts_adopt` keeps such accounts in `ui.signed_out_accounts`. They appear
as "Sign in as <name>" under Use an existing account and under SIGNED OUT in
Accounts.
Choosing one runs `marmot_sign_in_account` on the account worker, so no nsec
is needed. Remote-signer accounts are left out of that list. Their sign-out
copy says to connect the signer again.

A NIP-5F signer daemon on the same computer, such as nostrd or Amber
Desktop, can sign for an account (`app/local_signer.odin`,
`patches/mdk-local-signer.patch`). It listens at `$NOSTR_SIGNER_SOCKET`, else
`~/.local/share/nostr/signer.sock`. While the login menu shows, a probe
checks the socket every 5 s and offers "Use your <signer> account". Login
is the signer's `get_public_key`: its user picks the account and sees the
grants MDK's NIP-46 sessions ask for. Login then signs through it; the key
never reaches the app. The vault keeps `local-signer:<hex>` (socket and
name) and `local-signer-secret:<socket>`, the one secret a signer such as
Amber issues White Noise for all its accounts. Boot attaches the signer
again without contacting it. An account leaving the device sends
`disconnect`. Back and session stop call `marmot_local_signer_cancel_all`,
so an open prompt never holds up either.

A finished file save, export or backup toast offers "Show in folder", which
opens the folder through `open_external`. The toast stays up longer and
remains while the pointer is on it. OpenBSD and Android skip the button.

Images, GIFs and videos in a message lay out as a mosaic
(`album_layout` in `app/timeline.odin`): an album above the other attachments,
or one image or GIF at its natural size within 550x350. A lone video keeps its
own tile.

Video tiles render at up to 480 pixels wide, GIFs at up to 550. The preview requests its displayed
physical width, including UI zoom and display density, capped at the source
width. Resizing repaints paused frames too. Closing a shared fullscreen player
returns its texture to the inline cap without restarting playback.

Slideshow and PDF previous/next arrows dim at the first and last item.
Disabled arrows do not navigate; PDF attachment tiles use the same boundaries.

New chat and the group Members field search people the way Android and iOS
do. A typed name or Nostr address runs `marmot_search_users` over radius 1
to 2 after a 300 ms pause (`app/people_search.odin`). Hits list after the
matching contacts, ranked as MDK ranks them, and replace earlier copies of
the same person. Keys and links resolve locally and skip the search. The
status row shows progress from the frame the query changes, then offers a
retry when a radius timed out or the search failed. Typing past a query
cancels its worker within 100 ms.

Chats keeps DMs and groups in one inbox, with Unread and Groups filters.
Archived conversations live on the separate Archive page, not a Chats tab.
`Chat_Row_Ui.conversation_kind` preserves the engine's type; UNKNOWN
falls back to a DM only for an unnamed two-member conversation. Named pairs
remain groups. Accepted DMs keep an owned `peer_hex` for profile actions;
pending invitations never expose those actions. DM details omit group editing
and membership controls. Archived rows appear only in Archived, never in the
Chats, Unread or Groups filters, even when pinned. Archived conversations open
without being restored; their list loads through the account worker with
visible progress.

Product and geocache event metadata owns its strings after parsing. Keep each
type's owned fields in its fixed-size `nev_*_strings` array, shared by clone
and free; address refreshes release the old metadata before replacement.

The timeline, chat-list previews, search, mentions and exports classify
timeline records with `record_class` (`app/message_content.odin`); previews
and search read message words through `reading_text`. MDK applies accepted
edits, deletions and poll votes before a page reaches the app, so `plaintext`
is already the effective content and the app does not resolve edits. Marmot's
search matches the stored source, so its results are only candidates: a hit
must match the text the timeline shows. System sentences need UI-owned
profile labels, so search phrases and matches them in `search_drain`.

### Themes

A theme is a `themes/*.toml` pack, `#load`ed at build time and parsed into a
`Theme_Pack` (`app/theme.odin`). `apply_theme` copies the active pack into the
color globals (`BG`, `TEXT`, `ACCENT`, …) plus the structural metrics and
capability flags (`R_SCALE`, `BORDER_W`, `SCANLINES`, `PAPER_DECOR`, …).

**Never branch on theme identity.** Read the globals, and when a component
needs something no token covers, add a field to `Theme_Pack` and set it in
every pack instead of special-casing a theme by name. Users can drop their own
packs in `<data-dir>/themes/*.toml`.

### Secret vault

Every secret lives in one password-encrypted file, `<data-dir>/vault.db`
(`app/vault.odin`): Argon2id (19 MiB / 2 / 1) over the password, then
XChaCha20-Poly1305 over a JSON key→value map, atomically renamed into place at
mode 0600. There is no OS keychain and no plaintext key on disk.

`vault_gate.odin` runs *before* the runtime boots, because Marmot takes the
secret store at client construction (`marmot_client_new_with_secret_store`):
account signing keys land under `account:<label>` in the same file. The media
cache and the offline queue seal with the vault's blob subkey.

A wrong password fails the Poly1305 tag. There is no recovery. "Forgot your
password?" opens help that names the vault password apart from the nsec,
remote signer and backup file password, and offers no delete control. Only
its review step shows "Delete this vault", which removes the vault and
everything sealed under it. Typing, unlocking or a failed unlock closes both
steps.

The create-vault and change-password hints distinguish empty input, known
common passwords, other weak passwords, and passwords that meet the existing
40-bit estimate threshold. Common-password feedback uses the estimator's
whole-password corpus match; it does not change password acceptance.
A vault password below the threshold is accepted only from the warning's
"Use this password anyway" button, after the confirmation matches; any edit
withdraws it. Backup and key-export passwords still require 40 bits.

First run shows a two-step map in the gate, "Protect this device" then
"Create or use an account", and says the password does not create an
account. The login menu repeats that second label. The gate opens scrolled
to the top so the map is read first, and "Close White Noise" exits before
any vault or identity exists. Unlock keeps its own copy without the map.

## Packaging

Use `develop` for daily work and nightly staging builds. Release to `master`
through a reviewed PR that bumps `APP_VERSION` (`YYYY.M.D+REV`), updates
AppStream, adds `release-notes/YYYY.MM.DD.md`, and pins the MDK Stable
revision in `DEPS_PIN`. Use a two-parent merge commit. Approve the production
build for that commit. Test that run's artifacts for 2–4 days before running
`just tag-release <tag> <run-id>` to sign its `vYYYY.MM.DD` tag.

Approve the queued publication workflow to publish the tested artifacts
without rebuilding. Once the release is GitHub Latest, run
`just publish <tag>` to verify its assets and sign the NIP-82 announcements
for Orchard. Sync `master` back into `develop`, preserving the
MDK RC pin on `develop`. See the [release guide](docs/building.md#publish-a-production-release).

The Flatpak manifest is
`packaging/flatpak/dev.ipf.whitenoise.yml`; it builds
the app inside the Freedesktop 25.08 SDK (libmpv and poppler as modules,
network on during the build for cargo and the pinned clones), so it is a
self-published bundle, not a Flathub submission.

Desktop packages share the install tree from `scripts/install-tree.sh
<prefix> <id>`. The app reads data and helper programs from disk at runtime,
and `res_dir` and `helper_path` (`app/paths.odin`) resolve them relative to
the running binary, so that layout is a contract with them:

```
<prefix>/bin/whitenoise
<prefix>/lib/whitenoise-linux/wn-*                 helper programs
<prefix>/lib/whitenoise-linux/tts-lib/*.so         the speech runtime
<prefix>/share/whitenoise-linux/emoji/<set>/*.png  reaction and picker tiles
<prefix>/share/whitenoise-linux/emoji/<set>.bin    the picker's pixel pack
<prefix>/share/whitenoise-linux/emoji-catalog.tsv  the picker's search index
<prefix>/share/whitenoise-linux/fonts/*.ttf        the four bundled faces
```

Without that tree, `res_dir` falls back to `vendor/`, the path this was built
from, which is what a dev build wants and what a shipped binary must
never rely on. **Anything new the app reads from disk at runtime goes under
`res_dir()`, and gets copied there by `install-tree.sh`.** Programs go under
`lib/whitenoise-linux` instead, never `share/`. A dev build finds them beside
`build/app`. The data dir
defaults to `$XDG_DATA_HOME/whitenoise`, which is what lands the Flatpak's
data under `~/.var/app/<id>/data`.

Fonts are bundled because the stacks would otherwise depend on the host
distro's font layout, and the icon face in particular has no substitute (the
glyphs are Nerd Font private-use codepoints). Noto Sans CJK is the deliberate
exception: the `.ttc` is tens of megabytes, so Japanese falls back to the
system copy. The system paths behind the bundled ones in each stack cover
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
- **Fix root causes, not timing.** Never add a sleep, delay or poll to hide a
  race or wait for work. Block on a `sync.Cond` or `sync.Sema`, or call
  `frame_wake()`. `scripts/check-source.sh` rejects sleeps outside its
  allowlist.
- **MDK changes ship as patch files.** When a task needs a change in MDK,
  write it as `patches/mdk-<topic>.patch` against the `mdk-commit` pin and
  add it to `MDK_PATCHES` in `scripts/build.sh`. Never leave the change as
  uncommitted edits in `vendor/mdk`.
- Keep visibility tight: `@(private)` / `@(private = "file")` unless another
  file genuinely needs the symbol.
- **No code comments.** Never write one to explain, justify or apologize for
  code, including `ponytail:` notes. Existing comments are not precedent, and
  a comment defending a workaround is a bug report: fix the workaround.
  Put a constraint in a name, type, assertion, test or lint error. The only
  exception is an external fact the code cannot express, such as a protocol
  rule or a platform bug, in one line. `scripts/check-source.sh` caps the
  total, so a new comment has to replace an old one.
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
