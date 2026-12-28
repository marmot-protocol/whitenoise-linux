# .ngit — CI on the primary forge

ngit is this repo's primary forge; GitHub is a secondary mirror. `ngit-ci`
watches the repo over Nostr and runs `act/workflows/` using the
[NIP-C1 CI protocol](https://ngit.dev/protocol/ci/specification).

## Workflows

| File | Runs on | Notes |
| --- | --- | --- |
| `act/workflows/pr-native.yml` | ngit-ci | Native Linux build and tests on each proposal. |
| `act/workflows/pr-precommit.yml` | ngit-ci and GitHub | Canonical quality gate. Runs `.githooks/pre-commit` against the whole tree using an isolated Git index; normalization fails the gate. The hook maintains the byte-identical `.github/workflows/pr-precommit.yml` mirror. Edit the canonical file only. |
| `act/workflows/release-appimage.yml` | ngit-ci | Native build and tests, AppImage packaging, then a headless launch of the packaged app. Publishes the AppImage to Blossom. |
| `act/workflows/release-cross.yml` | ngit-ci | Linux ARM64 cross-build and packaged-app smoke run. |
| `act/workflows/release-windows.yml` | ngit-ci | Windows AMD64 cross-build and packaged-app smoke run under Wine. |
| `act/workflows/release-android.yml` | ngit-ci | Builds and verifies a debug-signed ARM64 APK on every `master` push. Publishes it to Blossom. |
| `.github/workflows/ci.yml` + `_build.yml` | GitHub | Linux release-profile builds. Quality gates come from the mirrored `pr-precommit.yml`. |
| `.github/workflows/release.yml` | GitHub | Tag-triggered (`v*`) GitHub Release of the build tarballs. |

## Boat workers

`wn-ngit-coordinator.exe.xyz` watches ngit and dispatches to Boat. It does
not build packages. Both coordinators use `wn-ngit-boat.service`.

| Service | Selectors | Signing key |
| --- | --- | --- |
| `wn-ngit-pr.service` | `ubuntu-24.04` | `npub14snvzh5t0vrz29xnl88aw7y35wfk3m9en7xmhjazazn29j9eq2hss4zh56` |
| `wn-ngit-staging.service` | `wn-ngit-staging`, `wn-ngit-windows` | `npub1a0kp3kryq6z4d4z4s3x5ju2stsl4lqu2dd4rqacyn7hejqlsamjqtwlf69` |

Install the Boat CLI, Bun, and the pinned coordinator binary in `/opt/wn-ngit`,
along with `boat-adapter.ts`, `boat-act.sh`, and `boat-guest.sh`. Install the
matching units from `runner/`. Use separate `wn-ngit` and `wn-boat` system
users. Sign the adapter into Boat as `wn-boat` using a scoped key with
`account.read`, `sandbox.read`, `sandbox.create`, `sandbox.delete-own`,
`snapshot.read`, `exec`, and `ssh`. Pass the key on stdin with
`boat login --key-stdin`.
The coordinator's signing key and Boat credential never enter job VMs.

Each job starts in a fresh large VM and discards its disk at teardown.
The adapter waits for hydration before extracting caches. Starting at
`ready` stalled on archive reads and failed a Windows extraction. The
adapter logs provisioning and hydration time for each staging worker.
Only signed `develop` revisions seed the PR snapshot; trusted `master`
builds seed the staging snapshots. The current PR snapshot holds
the Podman SDK and `/wn-ci/cargo-cache.tar`. The adapter reads its name from
`/var/lib/wn-seed/current.json` for each new PR job.
AppImage and Android use `wn-ngit-staging-70fd486b-android-pax`.
Only `release-android.yml` restores `/wn-ci/android-cache.tar`. It contains
the Android SDK, Cargo
target and toolchain state, and the stamped native dependency prefix. The
job still builds, signs, and verifies a fresh APK; the seed holds no APK or
signing key.

ARM64 staging uses `wn-ngit-staging-arm64-70f4e07f-preloaded`. Windows uses
`wn-ngit-staging-82ff7da6-cross-only`. Each job extracts `cross-cache.tar.zst`
and its target archive. The shared archive holds `cross/` and the patched
MDK checkout; the target archive holds its `worktree/build/cross/` subtree.
Windows keeps the SDK archive under `/wn-ci/images/`. The ARM64 seed keeps
the loaded image in `/wn-stage-containers`, mounted as nested Podman's image
store. Load the SDK there when building the seed, then drop the duplicate OCI
archive. A changed `Containerfile` still builds a new image. Leave the Windows
archive, native caches, and Android caches out of the ARM64 snapshot.
Seed through `scripts/ngit-cross.sh` so Cargo paths match inside `/work`.
Leave the compiled app, package staging trees, `dist`, and `build/cross-evidence`
out of the seed. Each run builds the app and boots the new package before
publishing it.

Run `scripts/ngit-stage.sh` before building the seed so Cargo and Rustup use
the same `/var/cache/wn-ci` paths as PR jobs. Pack the Cargo target, MDK
checkout, Rustup directory, and Cargo registry and Git volumes with GNU tar
`--format=pax`. A raw filesystem snapshot rounded some timestamps down to
whole seconds, making Cargo rebuild unchanged crates. Compress each cross
archive with `zstd -T4 -3`.

`wn-ngit-native-seed.timer` checks signed ngit `develop` every ten minutes,
because daily PRs target `develop` and it can pin a different MDK from `master`.
Only changes to the MDK pin, patches, or native build inputs start a refresh.
A fresh worker must run the native PR workflow without recompiling MDK before
the service switches the selector. Running jobs keep their original snapshot.
The selector records the previous snapshot for rollback.
Failed refreshes keep the selector in place and retry the same inputs at
most once an hour.

Install `boat-native-refresh.sh` and `boat-native-job.sh` in `/opt/wn-ngit`.
Create the `wn-native-seed` service account with home `/var/lib/wn-seed`.
Keep the home path short enough for Boat's SSH control sockets.
Import the maintainer's public OpenPGP key into that account's `gnupg` directory
and list the public SSH signing key in `/var/lib/wn-seed/allowed_signers` as
`danny@cyberguy.fyi ssh-ed25519 AAAA…`. The service account must be able to read it.
Sign in to Boat as `wn-native-seed` with a separate key scoped to `account.read`,
`sandbox.read`, `sandbox.create`, `sandbox.stop`, `sandbox.delete-own`,
`snapshot.read`, `snapshot.write`, `exec`, and `ssh`. Use the same Boat
account and organization as the adapter, whose key cannot write snapshots.
Before enabling the timer or starting the adapter,
run `boat-native-refresh.sh --adopt SNAPSHOT REVISION` as `wn-native-seed`
with `STATE_DIRECTORY=/var/lib/wn-seed`. Use a PR snapshot already
verified on a fresh worker and the exact signed `develop` revision that built it.
Read `journalctl -u wn-ngit-native-seed.service` for the qualification result.
Renew the refresh key before its Boat expiry. For rollback, stop the timer and
service, then atomically replace `current.json` with its `previous` object.

The kernel limits the worker's job container to 80% of VM CPU and leaves
8 GiB of physical RAM available. The container can use up to 8 GiB of disk
swap. The wrapper limits Cargo to one build job if `DEPS_PIN` or `patches/`
differs from the seed. Job output goes to ngit through the adapter; PR
workflows do not publish artifacts.

Install `wn-ngit-staging.service` with its own `wn-ngit-stage` system user.
Staging runs up to four `master` push jobs at a time, separate from the
four PR slots. Nested Podman uses a private ext4 directory. The outer
overlay does not support the writes needed to build the cross SDK.
Before deleting a worker, the adapter retrieves at most 1 GiB of staged ZIPs.
ngit-ci validates the archives and signs the results. Apply
`runner/ngit-ci-artifact-budget.patch` to the pinned coordinator source.
The patch keeps the 1 GiB export cap and limits Blossom to one artifact
upload at a time so the coordinator does not buffer several packages in RAM.
PR workers cannot use this artifact path or start privileged containers.

## wn-build-server

Both ngit slots are disabled. The GitHub Linux release runners on this
host are separate from ngit.

| Slot | Work | Selectors | Coordinator |
| --- | --- | --- | --- |
| 1 | Staging rollback | `wn-ngit-staging`, `wn-ngit-windows` | `npub1g60evye0t0adawuttrgl7xvymm7latgz86f6406kcfpx52mj8szqmjykaj` |
| 2 | PR rollback only | `ubuntu-24.04` | `npub16j3janvkrze82x22cl0f7p2nqeqlsck8dacfry4w58yh29gdlzxs4xdnv9` |

To roll back, start `ngit-ci@1` for staging or `ngit-ci@2` for PRs with its
matching adapter. Send `ngit ci request` to that slot and `ngit ci stop`
to the matching Boat coordinator.

`runner/` contains the SDK recipe, guest boot configuration, service templates,
slot mappings, and service-account policy. The deployed coordinator, adapter,
and guest-agent binaries come from upstream commit
`1dde76e67f7606438f38c0ee676a6b64b7e53560`; this is an unreleased source pin,
not the published 0.1.1 binary release. Binaries live under `/opt/ngit-ci/<commit>/`.

Apply `runner/ngit-ci-artifact-budget.patch` and `runner/ngit-ci-nip-c1.patch`
before building the coordinator; install it as `ngit-ci-whitenoise`.
The artifact-budget patch raises the upstream 256 MiB total export limit
to 1 GiB. The smaller limit rejects the ARM package even when the per-file
upload cap is higher. Coordinator services have a 2 GiB memory ceiling.
Archive structure, path, file-count, and cancellation checks remain unchanged.
The adapter and guest-agent binaries use the unmodified pin.

The NIP-C1 patch emits the published five-field job-result `q` tags in workflow
results and progress. Job conclusions remain in their signed Job Results.
Committish rejects the upstream pin's sixth field, hiding successful runs.
Nix recovery checks the same five-field identities
without rewriting signed history.

The guest starts from Debian 13's `20261021-2638` generic image. Its SDK image
uses the pinned base image, Odin, Rust, and SDL revisions in `runner/Containerfile`.
The worker tag is `localhost/wn-ngit-worker:<Containerfile-sha256>`; both
`runner/slot*.conf` mappings must match the image baked into the guest template.
A recipe change requires rebuilding that template, not pulling SDK packages in
every job. Restart the coordinator/adapter pairs while idle after installing
a new template. Install the guest files before sealing the template:

- `act.sh` as `/usr/bin/act`, with the pinned act binary at `/opt/ngit-ci/act`.
- `guest-cache.service` and `guest-ssh-key.service` as the corresponding
  `ngit-ci-mount-act-cache.service` and `ngit-ci-install-ssh-key.service` units.
- `guest-ssh-runtime.conf` as the SSH service drop-in; enable `podman.socket`.
- `guest-modules.conf` under `/etc/modules-load.d/`.
- `guest-grub.cfg` under `/etc/default/grub.d/`; run `update-grub`. Serial-only
  GRUB is required because the adapter deliberately omits a VGA device.
- The statically linked guest agent as `/usr/bin/ngit-ci-vsock-agent`.

Disable cloud-init and remove the bootstrap authorized key before sealing the
standalone `/var/lib/ngit-ci-vm/templates/template-exclusive-cache.qcow2` image.
Job SSH keys arrive through per-boot systemd
credentials. The host owns the read-only template; worker accounts cannot alter
it. Keep coordinator state directories private: they contain signing keys.

The guest runs Podman, including the Docker-compatible API used by act. There is
no Docker engine. Privileged build containers exist only inside the disposable
VM; jobs receive no container-daemon socket. Each VM has six vCPUs and 24 GiB
RAM; job containers are limited to six CPUs and 20 GiB. The shared host slice
caps aggregate CI CPU at 80%, with the existing memory guard stopping CI if less
than 8 GiB remains available.

The native build/test child drops `DAC_OVERRIDE` and `DAC_READ_SEARCH` while
retaining access to root-owned caches. Read-only-directory fixtures must fail
at the filesystem boundary, just as they do for an ordinary user.

## Persistent build state

Each slot has a separate 48 GiB loop-backed cache filesystem, mounted
`nodev,nosuid,noexec` on the host. Remove its empty `lost+found/` after formatting:
the adapter scans top-level directories as repository partitions.
The adapter partitions it by repository and trusted/untrusted authority and
evicts idle entries above 44 GiB. The guest mounts its selected scope with
`cache=loose`: metadata and data stay cached within the exclusive writer lease.
Do not modify an active scope from the host or share it with another guest.
`cache=mmap` failed APT signature/hash checks; `cache=loose` passed the full ARM
sysroot bootstrap without weakening package authentication.

`act.sh` binds the selected partition's `worker/` directly into the job at
`/var/cache/wn-ci`, without copying the cache on every run. After act exits,
including a failed build, `sync -f` flushes writeback before the adapter destroys
the guest and releases its lease.

`scripts/ngit-stage.sh` restores the exact workflow revision
from the coordinator's shallow checkout to the fixed `worktree/` path without
discarding ignored build outputs. Cargo registries, toolchains, MDK targets,
native archives, Odin objects, and AppImage
tools persist there. `scripts/ngit-cross.sh` also preserves the cross SDK as a
content-keyed OCI archive and retains its Rust and vcpkg state. Outputs still
follow the existing build scripts' input keys; a cache hit does not skip tests
or packaged-app smoke runs.

Native test executables are keyed by application, test, compiler, library, and
flag inputs. The app compiles its test executable once per input change. Each
isolated UI test runs that same executable in a fresh process. Cache hits still
run every selected test. Linux CI gives each test process two minutes to exit.
Compilation is outside that limit.

## Requests and results

The coordinators use `request-required` execution policy and advertise through
`wss://relay.cyberguy.fyi` and `wss://relay.ngit.dev`. A maintainer-signed
`ngit ci request <coordinator>` enables automatic service; `ngit ci stop
<coordinator>` withdraws it. Manual runs use `ngit ci trigger <coordinator>
<commit> --workflow <path> --ref <ref>`. Publish the branch's signed repository
state first; a manual non-proposal commit must be reachable from that state.

Check results with `ngit ci status <commit> --json --require-ci-trust
maintainer-directed`. Success means signed job/workflow results from the
requested coordinator, with the expected workflow revision and trigger
provenance. Blossom publishing is configured on the coordinator with a 1 GiB
artifact cap. Optional observability write tokens are not provisioned by these
files; no maintainer credentials are baked into the SDK or cache.
