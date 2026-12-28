#!/bin/bash
# Publishes the agent skill (Skills/swifttext, from the tagged tree) to ClawHub
# as `swifttext` at SwiftText's version, with the release notes as changelog.
# MissionControl's release recipe runs it after tagging, with MC_RELEASE_VERSION,
# MC_RELEASE_TAG and MC_RELEASE_NOTES_FILE set. Needs a signed-in `clawhub`
# (`clawhub login`). Safe to re-run: a version already on ClawHub is skipped.
# Keep the CLI current: requires >= 0.28.3 (MIT-0 terms acceptance and publish
# --dry-run support). Upgrade with `npm install -g clawhub@latest`.
#
#   DRY_RUN=1 Scripts/release-clawhub.sh 2.10.0   # clawhub --dry-run, publishes nothing

set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

VERSION="${MC_RELEASE_VERSION:-${1:-}}"
if [[ -z "$VERSION" ]]; then
    echo "usage: $0 <version>   (or set MC_RELEASE_VERSION)" >&2
    exit 64
fi
TAG="${MC_RELEASE_TAG:-$VERSION}"
SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)/Skills/swifttext"

# Check before inspect as well as publish, including dry runs. --version is an
# inspect/publish option; the CLI itself reports its version via --cli-version.
CLI_REQUIREMENT="ClawHub CLI >= 0.28.3 is required for MIT-0 terms acceptance and publish --dry-run. Install/update with: npm install -g clawhub@latest"
if ! command -v clawhub >/dev/null 2>&1; then
    echo "clawhub not found. $CLI_REQUIREMENT" >&2
    exit 1
fi
if ! CLI_VERSION="$(clawhub --cli-version)"; then
    echo "Could not read clawhub --cli-version. $CLI_REQUIREMENT" >&2
    exit 1
fi
if [[ ! "$CLI_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Unrecognized clawhub --cli-version output: '$CLI_VERSION'. $CLI_REQUIREMENT" >&2
    exit 1
fi
# Compare numeric components, rather than strings (0.100.0 is newer than 0.28.3).
if ! awk -F. '{ exit !(($1+0 > 0) || ($2+0 > 28) || ($2+0 == 28 && $3+0 >= 3)) }' <<< "$CLI_VERSION"; then
    echo "ClawHub CLI $CLI_VERSION is too old. $CLI_REQUIREMENT" >&2
    exit 1
fi

# A version still in ClawHub's security review isn't visible yet; a re-run
# during review then fails on the duplicate instead of publishing twice.
if clawhub --no-input inspect swifttext --version "$VERSION" --json >/dev/null 2>&1; then
    echo "ClawHub already has swifttext $VERSION"
    exit 0
fi

CHANGELOG="SwiftText $TAG: https://github.com/Cocoanetics/SwiftText/releases/tag/$TAG"
if [[ -s "${MC_RELEASE_NOTES_FILE:-}" ]]; then
    CHANGELOG="$(cat "$MC_RELEASE_NOTES_FILE")"
fi

PUBLISH_ARGS=(--no-input publish "$SKILL_DIR" --slug swifttext --name SwiftText --version "$VERSION" \
    --changelog "$CHANGELOG")
if [[ "${DRY_RUN:-0}" == 1 ]]; then
    PUBLISH_ARGS+=(--dry-run)
fi
clawhub "${PUBLISH_ARGS[@]}"
