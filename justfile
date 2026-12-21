set positional-arguments

# List available commands.
default:
    @just --list

# Build the local app and smoke executable.
build:
    @scripts/build.sh local

# Build and run the tests used by CI.
test:
    @scripts/build.sh test

# Replay search.keyboard or offline.send (WN_OFFLINE_SEED overrides the seed).
verify feature:
    @bash tests/verify.sh "$1"

# Reload code in-process, preserving the window and vault unlock.
dev *args:
    @scripts/dev.sh "$@"

# Run the built app, optionally with a data directory.
run *args:
    @build/app "$@"

# Stage dependencies and native helpers without building the app.
stage:
    @scripts/build.sh stage

# Check code reload, unlock preservation, and failed-build recovery.
test-reload:
    @tests/dev-reload-test.sh

# Regenerate and merge gettext catalogs.
translations:
    @scripts/update-translations.sh

# Tag the soaked production run and queue publication.
tag-release tag run:
    @bash scripts/tag-release.sh "$@"

# Sign and announce the specified GitHub Latest release.
publish tag:
    @scripts/publish.sh "$@"
