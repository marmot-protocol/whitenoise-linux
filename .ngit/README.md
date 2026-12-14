# .ngit — CI on the primary forge

ngit is this repo's primary forge; GitHub is a secondary mirror. `ngit-ci`
watches the repo over Nostr and runs `act/workflows/` using the
[NIP-C1 CI protocol](https://ngit.dev/protocol/ci/specification).

## Workflows

| File | Runs on | Notes |
| --- | --- | --- |
| `act/workflows/pr-native.yml` | ngit-ci | Loads the policy and signer keys from mirrored `master`. Compares the exact proposal head against its signed `develop` or `master` target. Runs the native build and tests if that comparison is unavailable or the proposal does not qualify for the static lane. |
| `act/workflows/pr-precommit.yml` | ngit-ci and GitHub | Canonical quality gate. Runs `.githooks/pre-commit` against the whole tree using an isolated Git index; normalization fails the gate. The hook maintains the byte-identical `.github/workflows/pr-precommit.yml` mirror. Edit the canonical file only. |
| `.github/workflows/ci.yml` and `cross.yml` | GitHub Actions | Tests mirrored `develop` on Boat and uploads nightly staging packages. Full PR builds, including cross builds, use GitHub-hosted runners without release credentials. |
| `.github/workflows/release.yml` and `promote.yml` | GitHub Actions | Builds the approved production source from `master`. Publication uses those same packages without rebuilding. |

The static lane requires every introduced commit to be signed by a key in
the base tree's `packaging/ci/team-signers.asc`. Each such commit needs one
`Local-Checks:` trailer and one `Local-Review:` trailer naming the reviews.
These are signed author assertions, not reviews run by CI. Missing history,
untrusted signatures, and changes to gate policy take the full build lane.
Maintainers inspect the base-to-head diff of policy changes because both
forges can run PR-authored workflow YAML. Neither lane skips pre-commit or
the maintainer's review.

The ngit coordinators run on exe.dev and dispatch to Boat. Their deployment
files are on the `ci/boat-cutover` branch.

The Android staging APK now comes from [GitHub nightly CI](../docs/building.md#download-nightly-staging-builds),
not ngit or Blossom. It uses a new app ID and key, and cannot update the old
APK or open its vault. Local debug builds still use the old app ID. Back up
the old worker key if you need to update an existing debug install locally.

## Requests and results

Both coordinators use `request-required` execution policy and advertise through
`wss://relay.cyberguy.fyi` and `wss://relay.ngit.dev`. A maintainer-signed
`ngit ci request <coordinator>` enables automatic service; `ngit ci stop
<coordinator>` withdraws it. Manual runs use `ngit ci trigger <coordinator>
<commit> --workflow <path> --ref <ref>`. Publish the branch's signed repository
state first so the commit is reachable.

Check results with `ngit ci status <commit> --json --require-ci-trust
maintainer-directed`. Blossom publishing is configured on the coordinator with a
1 GiB artifact cap. Optional observability write tokens are not provisioned by
these files; no maintainer credentials are baked into the SDK or cache.
