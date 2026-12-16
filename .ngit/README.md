# .ngit: CI on the primary forge

ngit is this repo's primary forge; GitHub is a secondary mirror. `ngit-ci`
watches the repo over Nostr and runs `act/workflows/` using the
[NIP-C1 CI protocol](https://ngit.dev/protocol/ci/specification).

## Workflows

| File | Runs on | Notes |
| --- | --- | --- |
| `act/workflows/pr-native.yml` | ngit-ci | Checks `scripts/pr-gate.sh` against mirrored `master` and the signed `develop` or `master` target; runs the native build/test suite when ineligible for the static lane. |
| `act/workflows/pr-precommit.yml` | ngit-ci and GitHub | Canonical pre-commit gate. Runs `.githooks/pre-commit` on an isolated index. Edit this file only; the hook refreshes `.github/workflows/pr-precommit.yml`. |
| `.github/workflows/ci.yml` and `cross.yml` | GitHub Actions | Tests mirrored `develop` on Boat and uploads nightly staging packages; full PR builds run without release credentials. |
| `.github/workflows/release.yml` and `promote.yml` | GitHub Actions | Builds approved production releases from `master`; promotion publishes without rebuilding. |

The ngit coordinators run on exe.dev and dispatch to Boat (deployment files live
on the `ci/boat-cutover` branch).

The Android staging APK now comes from [GitHub nightly CI](../docs/building.md#download-nightly-staging-builds),
not ngit or Blossom. It uses a new app ID and key, and cannot update the old
APK or open its vault. Local debug builds still use the old app ID; back up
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
