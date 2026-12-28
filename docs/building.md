<sub>GUIDE&ensp;·&ensp;BUILDING FROM SOURCE</sub>

# Building from source

### Two commands build it; the first one also fetches the dependencies.

Install the tools with Nix or your distribution, then run `just build` and `just run`. The second half of this page is for maintainers: cross builds, releases and signing keys.

<picture>
  <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="../assets/docs/building-first-build-narrow-dark.svg">
  <source media="(max-width: 600px)" srcset="../assets/docs/building-first-build-narrow-light.svg">
  <source media="(prefers-color-scheme: dark)" srcset="../assets/docs/building-first-build-dark.svg">
  <img alt="What the first just build stages. Fetch: clone the pinned Marmot revision and build its C bundle, fetch ufbx and Bragi, build Odin's STB archives if the installation lacks them. Extract: the SHA-256-pinned emoji bundle, about 85 MB, unpacked with zstd, its sets extracted concurrently, plus speech and font archives; cold font and emoji staging took 0.86 to 1.62 seconds. Reuse: later builds reuse the staged dependencies." src="../assets/docs/building-first-build-light.svg" width="880">
</picture>

## Build it with Nix on x86-64 Linux

`nix develop` supplies the build tools and libraries from the flake. From this checkout, run:

```sh
nix --extra-experimental-features 'nix-command flakes' develop
just build
just run
```

To run one command without opening a shell, pass it to `nix develop -c`:

```sh
nix --extra-experimental-features 'nix-command flakes' develop -c odin version
```

| Tool | Version in the flake |
| --- | --- |
| Odin | upstream dev-2026-12 release binary, the same compiler CI uses |
| LLVM | 21, including Clang, LLD and `llvm-config` |
| OLS | dev-2026-10, pinned through the nixpkgs lock |
| Rust | 1.100.1; install that toolchain with `rustup` if it is not already available |
| Cargo output | `target/nix` in the working directory, unless `CARGO_TARGET_DIR` is set |

The GUI needs access to your desktop session, display and audio sockets, and GPU devices. Both `nix develop` and the FHS environment use the host graphics driver profile on NixOS and Nix Mesa elsewhere. To enter the FHS environment, run `nix --extra-experimental-features 'nix-command flakes' run .`. It does not require a global `nix-ld` setup. The first build still downloads the pinned dependencies and resource bundles described below.

## Build it with your distribution's packages

You need:

- **`just` and the [Odin dev-2026-12 release binary](https://github.com/odin-lang/Odin/releases/tag/dev-2026-12).**
- **A C and C++ compiler, CMake, Python 3.10 or newer, and a Rust toolchain with `rustfmt`.** Marmot's C bundle is built from source, and its build script generates the C bindings with Python. The native Linux release build links the app with LLD.
- **SDL 3.4 or newer and the media libraries the viewers bind.** Flatpak bundles SDL because the Freedesktop 25.08 SDK ships SDL 3.2.

**Debian / Ubuntu** (SDL3 needs 25.04 or newer, or a source build):

```sh
sudo apt-get install -y just pkg-config cmake clang lld git curl python3 \
  libsdl3-dev libarchive-dev libmpv-dev libpoppler-glib-dev libcairo2-dev libglib2.0-dev \
  libcurl4-openssl-dev libfreetype-dev libwebp-dev \
  libavformat-dev libavcodec-dev libavutil-dev libswresample-dev zstd
```

**Arch:**

```sh
sudo pacman -S --needed just rust cmake clang lld python sdl3 libarchive mpv ffmpeg poppler-glib cairo glib2 curl freetype2 libwebp zstd
```

**Then:**

```sh
git clone https://relay.ngit.dev/npub1ven4zk8xxw873876gx8y9g9l9fazkye9qnwnglcptgvfwxmygscqsxddfh/darkmatter-linux.git
cd darkmatter-linux
just build
just run
```

## What the first build downloads and unpacks

The first build clones the pinned Marmot revision and builds its C bundle, fetches ufbx and Bragi, and extracts the SHA-256-pinned emoji bundle with `zstd`. It also builds Odin's STB archives when the installation lacks them. Later builds reuse the staged dependencies.

- **Archives extract without restoring ownership.** The native Linux build unpacks speech, font, and emoji archives this way, so it can run as root inside Flatpak's restricted user namespace.
- **Marmot's OpenSSL stays private.** Native Linux builds, Linux tarballs, and app test binaries hide the symbols in `libmarmot_c.a` from shared libraries. This keeps Marmot's bundled OpenSSL separate from libcurl's shared TLS libraries during certificate verification.
- **The emoji bundle is about 85 MB to download.** It contains each set's PNGs, catalog, licenses and `emoji/<set>.bin` pixel pack; its independently compressed sets are extracted concurrently.
- **Cold staging takes about a second.** Cold font and emoji staging measured 0.86-1.62 seconds on a Ryzen AI MAX+ 395 across three fresh-output runs, including archive verification and extraction, but excluding downloads and without flushing filesystem caches.

The app reads the active set's fixed-size RGBA data at startup (and again when you pick another set in Appearance) and uploads only visible picker rows, so opening, scrolling, and searching do not launch PNG decoders for catalog emoji.

| Emoji pack | Uncompressed size |
| --- | --- |
| Each pack | about 119 MiB |
| OpenMoji, with its own extra emoji | 153 MiB |
| All three | about 391 MiB of resources; only the active one is resident |

They ship beside `emoji-catalog.tsv` in every package.

<details>
<summary><b>Regenerating the emoji bundle, which normal builds never do</b></summary>

Maintainers regenerate the bundle with `bash scripts/emoji-bundle.sh`, using librsvg 2.62.3, cairo 1.18.4 and Odin's STB headers. The script uses the upstream pins in `DEPS_PIN` and fixed archive metadata. Upload its output to the `deps` release, then update `emoji-bundle-file` with the printed SHA-256 and download URL. Normal builds need no SVG renderer or host emoji-packer compilation.

</details>

## Where CI builds run

| Builds | Where |
| --- | --- |
| ngit PR checks | Boat, dispatched by the exe.dev coordinator |
| GitHub nightly builds | Boat workers, with Android signing on GitHub-hosted Ubuntu |
| GitHub Linux release builds | GitHub-hosted Ubuntu dispatches disposable Boat workers |
| OpenBSD | KVM guest inside a Boat worker |
| GitHub pull requests | GitHub-hosted runners, no Boat credentials |
| macOS | GitHub-hosted `macos-15` |
| GitHub Release publication and pre-commit gate | GitHub-hosted Ubuntu |

The Boat key in `wn-boat-build` can start, access, and delete its own workers
in the `wn-github-build` Boat environment. Rotate the key before it expires.
The key stays on GitHub. Each job sends only the settings it needs and copies
its artifacts back for upload.

Nightly jobs start from the Boat snapshots `wn-github-native`,
`wn-github-android` and `wn-github-flatpak`. A snapshot holds the SDK, crates,
Cargo output and other dependency caches, so an unchanged MDK is not compiled
again. Every native run still runs every test. The Android and Flatpak jobs
start beside the native job, and signing waits for all three.

Each job replaces its own snapshot after it succeeds if `DEPS_PIN`, `patches/`,
an SDK or package recipe, or `svg-decoder/Cargo.lock` changed. The Flatpak job
also replaces its snapshot when the SDK image it builds in changes. A `develop`
push that touches those files runs the jobs right away and signs nothing. If a
snapshot cannot be restored, the job warns and builds from a blank worker.
Restore times vary by host, so a job starts three workers, keeps the first one
ready, and deletes the others. If a restored snapshot breaks the build, run the
workflow by hand with `cold` selected to replace it.

The key needs `snapshot.read` to start from a snapshot and `snapshot.write` to
replace one. Production releases never use them. Workers use Boat's `large`
size (8 vCPUs, 16 GB), except OpenBSD, which asks for `xlarge`.

## Cross releases for other platforms

`scripts/cross-build.sh TARGET` builds one of these. `WN_TARGET=TARGET scripts/build.sh` invokes the same path; the normal `scripts/build.sh` remains a native Linux build. Each target has separate objects, Rust output, libraries and package files under `build/cross/TARGET`; finished archives go to `dist/`.

| Target | Built on | Notes |
| --- | --- | --- |
| `linux-arm64` | the amd64 Linux container | extracts an Ubuntu 24.04 target sysroot without running ARM compilers |
| `linux-amd64` | the amd64 Linux container | not a cross build, but the same portable tarball recipe as `linux-arm64` |
| `windows-amd64` | the amd64 Linux container | LLVM-MinGW 20260922 with UCRT and libc++; Windows 10 or newer supplies UCRT |
| `darwin-arm64`, `darwin-amd64` | a Mac | Apple's SDK is licensed there |
| OpenBSD amd64 | OpenBSD 7.9 | `scripts/openbsd-build.sh`; there is no cross toolchain for it |

The supplied amd64 Linux container includes the cross compilers and package tools:

```sh
podman build -f packaging/cross/Containerfile -t whitenoise-cross packaging/cross
podman run --rm -v "$PWD:/work" whitenoise-cross linux-arm64    # or linux-amd64
podman run --rm -v "$PWD:/work" whitenoise-cross windows-amd64
```

<details>
<summary><b>What goes into a cross package, and how each piece is pinned</b></summary>

Windows uses LLVM-MinGW paired with Rust's `x86_64-pc-windows-gnullvm` target. Its separate vcpkg triplet avoids reusing GCC/MSVCRT libraries.

Odin emits target objects; the target C linker links the app with Marmot, STB, the app shims and media libraries. Odin compiles Bragi's C API into the `wn-math` object; the C++ linker links it with the Cairo drawing replay shim (`libwnmath.a`) and Cairo.

Source revisions are pinned in `DEPS_PIN`, and Windows/macOS dependency recipes are pinned by the vcpkg baseline in `packaging/cross/vcpkg.json`. FFmpeg includes dav1d for CPU AV1 decoding on Windows and macOS. Speech uses the same pinned upstream sherpa-onnx CPU runtime as the native build.

Packages include the speech/font helpers, their loader dependencies, fonts, emoji data and licenses. The GUST font license is checked in at `assets/fonts/GUST-FONT-LICENSE.txt` and staged locally by native and cross builds, without contacting CTAN mirrors.

</details>

### macOS

macOS bundles build on a Mac, where Apple's SDK is licensed: Xcode or its Command Line Tools supply it, and no Apple account is needed. An Apple silicon Mac builds both architectures; Odin publishes no compiler for Intel Macs. `scripts/macos-setup.sh` installs the pinned tools with Homebrew (GNU userland, bash 5, Odin, Bun, Meson) the way the container does on Linux, and needs Homebrew, rustup and the Command Line Tools already present:

```sh
scripts/macos-setup.sh ~/.cache/whitenoise-macos-tools
source ~/.cache/whitenoise-macos-tools/env
scripts/cross-build.sh darwin-arm64    # or darwin-amd64 for Intel
```

The build uses Xcode's clang with a pinned `-arch` and a macOS 13 deployment target, then signs every Mach-O file and the bundle ad hoc with `codesign`.

### OpenBSD

OpenBSD builds natively on OpenBSD 7.9. `scripts/openbsd-build.sh` lists the packages to install in its header, builds the pinned Odin release from source (OpenBSD has no Odin package), runs `scripts/build.sh`, and packs the install tree as `dist/WhiteNoise-<version>-openbsd-amd64.tar.gz`:

```sh
doas pkg_add bash git cmake ninja gmake coreutils llvm%21 rust rust-rustfmt python%3 unzip-- \
  sdl3 libarchive libwebp mpv poppler cairo curl glib2 ffmpeg zenity zstd
bash scripts/openbsd-build.sh
```

Run the build as your normal user, with `sudo` or `doas` configured for package staging. The script tests a root-owned installation, including an Xvfb window that resizes and closes under confinement.

- **Rust is older there.** OpenBSD's Rust package (1.94) is older than the toolchain Marmot pins, so `scripts/build.sh` enables the one unstable feature the build needs (`cfg_select`) on OpenBSD.
- **The data size limit goes up.** The build also raises the per-process data size limit, which rustc and Odin's optimizing build otherwise run out of.
- **Reading aloud and dictation are left out.** sherpa-onnx publishes no OpenBSD runtime, so those features report that they could not start.

### Checking cross builds

GitHub's full PR gate and the production build call `.github/workflows/cross.yml`. Linux ARM64 and Windows compile before running their emulator checks. OpenBSD builds natively inside its guest.

| Job | What it proves |
| --- | --- |
| Linux ARM64, Windows | extracts the shipped archive and requires a headless launch to produce a screenshot under QEMU or Wine |
| macOS | builds and launches both bundles on Apple silicon, using Rosetta for the Intel bundle |
| OpenBSD | boots the OpenBSD 7.9 image from [cross-platform-actions](https://github.com/cross-platform-actions/action) under QEMU, builds and packages inside it, and launches the packaged binary headless there |

The cross-architecture Linux smoke uses a temporary package view with helper launchers that re-enter QEMU, including helpers launched with an empty environment. It runs the shipped executables and libraries, with only glibc supplied by the target sysroot.

Platform-specific Odin code can be checked from Linux before building a package:

```sh
odin check app -target:windows_amd64 -define:WN_TARGET=windows-amd64
odin check app -target:openbsd_amd64 -vet-unused-imports
```

These commands type-check the app; they do not link it or verify runtime behavior.

## Publish a production release

Daily work goes to `develop`, where nightly staging builds use the MDK RC
pin. Production builds use a reviewed release PR merged to `master`.

1. Pick the green Staging commit from the nightly's `provenance.json`. If its MDK RC has not reached Stable, run `just promote-rc <rc-version>` in the MDK repository. Check that the Stable promotion's `source_sha` matches the nightly's `mdk_commit`.
2. Branch `release/YYYY.MM.DD` from that commit. Bump `APP_VERSION` in `app/advanced.odin` to `YYYY.M.D+REV`. Pick a date later than the current stable release. Add the full version to `<releases>` in `assets/whitenoise-linux.metainfo.xml`. Pin the MDK Stable `release_sha` in `DEPS_PIN` and add `release-notes/YYYY.MM.DD.md`. After review, land the release PR on `master` with a two-parent merge commit. Do not squash or rebase it onto `master`.
3. The version bump selects the resulting `master` commit for `release.yml`. Approve the build in GitHub Actions and wait for it to succeed. Record that run ID. The build uploads packages as Actions artifacts and does not publish a GitHub Release.
4. Download the packages from that run and verify them against `SHA256SUMS.txt` from the `production-manifest` artifact. Check that `release-source.json` names the reviewed commit. Use those exact packages for 2–4 days. If a fix is needed, bump the revision in a new release PR and restart the soak with the new artifacts.
5. Run `just tag-release <tag> <run-id>` from a checkout with the ngit `origin` and access to the GitHub mirror. Use the date in `APP_VERSION` as `vYYYY.MM.DD`, without the revision. The command checks the selected run's manifest, signs one tag on the exact `master` commit, pushes the same tag to both forges, and queues `promote.yml`.
6. Approve publication in GitHub Actions. The workflow verifies and publishes the selected run's packages without rebuilding them. Check that [GitHub Latest](https://github.com/marmot-protocol/whitenoise-linux/releases/latest) points at the new tag.
7. Run `just publish <tag>` to announce the release to Orchard. It checks GitHub Latest and the version before asking for a signer. It verifies the downloaded assets before signing any announcement.
8. Sync `master` back into `develop`. Keep the MDK RC pin from `develop` when merging `DEPS_PIN`, so the next nightly does not switch to MDK Stable.

### Configure production approvals

Before the first production run, create the `wn-production-build` and
`wn-production-publish` environments in the GitHub repository settings.
Set required reviewers for both, disallow bypass, and allow deployments
only from `master`.
The workflows check the approval history and stop if no reviewer approved
the run. An environment GitHub creates on demand is not enough.

Keep immutable releases enabled. Add a repository tag ruleset for `v*` with
**Restrict updates** and **Restrict deletions** and no exclusions. Leave tag
creation allowed. CI verifies those rules. The repository owner must keep the
ruleset's bypass list empty because the CI token cannot read it. Configure
package signing as described below. The release maintainer needs a trusted
Git signing key, tag push access to both forges, and permission to dispatch
publication on GitHub.

If a build fails, dispatch a fresh run for the same merge and approve it:

```sh
gh workflow run release.yml --ref master -f source_sha=<merge-sha>
```

The workflow refuses to replace a retained successful run of the same merge.
If publication fails, run `just tag-release <tag> <run-id>` again and approve
publication. Do not rerun production jobs from an earlier approval.

Before the first live publication, rehearse both approvals with a
scratch-only revision that points the workflow repository guards and tag
command at the scratch GitHub and ngit repositories. Keep the approval and
signature checks enabled. Check that building leaves GitHub Latest unchanged
and that publication moves Latest only after approval. Compare the published
files with the build run's checksums and verify the AppImage, Sparkle, and
Windows update feeds on Latest.

One NIP-82 release lists all five assets and is sent to `wss://relay.cyberguy.fyi`, `wss://relay.orchard.rocks`, and `wss://relay.ditto.pub`. Orchard uses the publisher in `zapstore.yaml`; `orchard.txt` records that public key for its repository check. Zapstore's relay is left out because it accepts only apps with an `android-arm64-v8a` build.

### Signing the announcement with the White Noise identity

The release publisher is the White Noise identity, `npub1whtn0s68y3cs98zysa4nxrfzss5g5snhndv35tk5m2sudsr7ltms48r3ec`.

1. Run `just publish <tag>` for the current immutable GitHub Latest release.
2. Paste its `bunker://` URL at the hidden signer prompt.
3. Approve the seven NIP-46 signing requests: one kind 32267 listing, five kind 3063 assets, and one kind 30063 release.

The publisher checks the returned signing key before sending each event. The bunker URL stays out of command arguments and shell history; exporting the White Noise private key is not required.

The Flatpak build prepares Orchard's manifest, config, layer, and bootstrap OCI archive from the finished sandbox tree. These files and their checksums are hosted on the GitHub release; a registry account and another signing key are not needed. Preparation uses the Orchard revision in `DEPS_PIN` and does not publish events. The signed announcement happens during `just publish`, so a tag push alone does not add a version to Orchard.

## Release signing keys

The public keys are committed; private keys stay in Actions secrets and maintainer backups. Missing or mismatched release keys fail packaging.

| Platform | Secret | Matches | Without it |
| --- | --- | --- | --- |
| Windows | `JSIGN_*` (below) | not applicable | packages are unsigned |
| AppImage | `WN_APPIMAGE_SIGNING_KEY`, an armored GPG private key | `packaging/appimage-update-key.asc` | packaging fails |
| macOS | `WN_SPARKLE_PRIVATE_KEY`, a base64 Ed25519 seed | `packaging/sparkle-public-key.txt` | packaging fails |

<details>
<summary><b>Windows: unsigned until someone configures jsign</b></summary>

The production build prepares the Windows installer, portable zip, and Velopack's feed (`releases.win.json`, `assets.win.json`, `RELEASES`, and `.nupkg` packages). The build first downloads the previous stable release so Velopack can also produce a delta package. Only approved publication puts that feed on GitHub Releases.

Windows packages are unsigned unless `JSIGN_STORETYPE` is configured. Unsigned builds may trigger Windows publisher and SmartScreen warnings. To enable Authenticode signing with [jsign](https://ebourg.github.io/jsign/), set:

| Name | Kind | Value |
| --- | --- | --- |
| `JSIGN_STORETYPE` | repository variable | jsign's `--storetype`, for example `PKCS12` or `TRUSTEDSIGNING` |
| `JSIGN_ALIAS` | repository variable | required with `JSIGN_STORETYPE` |
| `JSIGN_STOREPASS` | secret | required with `JSIGN_STORETYPE` |
| `JSIGN_KEYSTORE_BASE64` | secret, or the next one | a base64 keystore file, such as a `.p12` |
| `JSIGN_KEYSTORE` | secret, or the previous one | a cloud keystore name or endpoint |

Local builds sign when the same `JSIGN_*` variables are passed to the container. Staging builds (a non-release version) keep a plain zip and never join the update feed.

</details>

<details>
<summary><b>AppImage: a GPG key and a separately built updater</b></summary>

`bash scripts/bundle-appimage.sh ./linuxdeploy AppDir` adds a matched glibc and loader to the tree from `scripts/install-tree.sh`. Launchers pass the private library path to the loader without exporting it to host commands. The libc source package and version are recorded in `usr/lib/SOURCE.glibc`.

The image bundles the build SDK's PipeWire client modules. They connect to the host daemon and use the host's client configuration when present. `app/appimage-host-env.txt` lists which settings to remove before running host tools or an updated image. The app embeds these rules for native process launches. `scripts/appimage-runtime.sh` uses them to generate the shell launchers. The rules preserve host settings and remove bundle paths even when an `APPDIR` containing a colon needs a `/proc` alias.

For signed releases, build the updater with `scripts/build-appimage-updater.sh` and pass `build/appimage-update-lib` as the third argument to `scripts/bundle-appimage.sh`. The updater directory includes its own copy of the runtime so it can run after the AppImage unmounts. `scripts/sign-appimage.sh` embeds the identity of `WN_APPIMAGE_SIGNING_KEY` and the signature in the image.

</details>

<details>
<summary><b>macOS: Sparkle signs the updates, not the app</b></summary>

Each architecture publishes its own signed update archive and `appcast-<arch>.xml` on the GitHub release. Sparkle archive signatures authenticate updates independently of the bundle's ad-hoc code signature; they do not add Developer ID signing or notarization.

</details>

### Backing up the keys in KeePass

To store a generated key backup in KeePass, close that database in the GUI and run:

```sh
scripts/store-release-keys.sh /path/to/passwords.kdbx /path/to/key-backup
```

The script uses the native or Flatpak KeePassXC CLI and prompts for the database password. It creates `White Noise release signing keys` with the AppImage private key, Sparkle seed and Sparkle PEM as attachments, then reads each one back for comparison. Reruns verify existing attachments and add missing ones, but stop if a stored key differs. Nothing is overwritten; source keys are not deleted. Pass KeePassXC unlock options after the two paths if needed, for example `-k /path/to/keyfile` or `--no-password`.

## Download nightly staging builds

The [nightly CI run](https://github.com/marmot-protocol/whitenoise-linux/actions/workflows/ci.yml)
is scheduled for 03:17 UTC and builds the mirrored `develop` commit. It can also run
on manual dispatch from `develop`. Download
`whitenoise-staging-<full-sha>` from a successful run's artifacts. It contains
the x86-64 AppImage, x86-64 Flatpak, signed ARM64 Android APK, and
`provenance.json` with the exact MDK RC version and commit. Linux uses the
staging desktop ID `dev.ipf.whitenoise.staging`. The Android staging app ID is
`dev.ipf.whitenoise.linux.staging`. These builds keep their data separate
from production. Nightly artifacts do not go to GitHub Releases or the stores.

Keep `master` as the ngit default and `develop` as the GitHub default.
GitHub schedules nightlies from `develop`, but production builds and
publication still require `master`. Protect both branches explicitly so
changing the default cannot move the protection. The nightly requires an
immutable `marmotc` RC and its upstream RC record. MDK expires superseded
RCs after 30 days. Merge a new RC pin before the old release expires.

Allow `develop` in `wn-boat-build`. Restrict `wn-staging-signing` to
`develop` without reviewer approval so scheduled runs can sign the APK.
Set `WN_STAGING_ANDROID_KEYSTORE_BASE64` to a base64-encoded staging-only
PKCS#12 keystore with the alias `whitenoise-staging`. Set
`WN_STAGING_ANDROID_STOREPASS` to the password shared by the keystore and
the key. Back up the keystore. Existing staging installs accept updates only
with the same signing key.

### Build the Android APK locally

On x86-64 Linux, use the same pinned Odin and Rust toolchains as the desktop build. Install a JDK 17 or newer, the Android API 36 platform, Build Tools 36.0.0, and NDK 30.0.16248370. See [the CI Containerfile](../packaging/ci/Containerfile) for the Ubuntu packages CI installs.

```bash
bash scripts/android-build.sh android-arm64
```

Set `JAVA_HOME` to your JDK and `ANDROID_HOME` to your SDK. The script produces `build/cross/android-arm64/WhiteNoise-arm64-v8a-debug.apk`. Use `android-amd64` for an x86-64 emulator. Both builds require a user systemd session and reserve 8 GiB of available RAM for the rest of the system.

The local debug APK is for sideloading and is not part of the nightly artifacts. It does not update the separate White Noise Android app.

<sub>[Back to the README](../README.md#further-reading)</sub>
