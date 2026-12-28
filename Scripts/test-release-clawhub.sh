#!/bin/bash
# Offline regression checks: bash Scripts/test-release-clawhub.sh [script-under-test]
# Exported functions intercept every ClawHub call, even on hosts with it installed.
set -euo pipefail
SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/release-clawhub.sh}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/swifttext-clawhub.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
export CALLS="$WORK/calls"

clawhub() {
    echo "$*" >> "$CALLS"
    case "$*" in
        --cli-version) printf '%s\n' "$STUB_VERSION"; return "${VERSION_STATUS:-0}" ;;
        *inspect*) return "${INSPECT_STATUS:-1}" ;;
        *publish*)
            if [[ "$STUB_VERSION" == 0.7.0 ]]; then
                echo 'MIT-0 license terms must be accepted to publish skills' >&2
                return 1
            fi
            return 0 ;;
        *) return 99 ;;
    esac
}
export -f clawhub

run() {
    : > "$CALLS"
    if STUB_VERSION="$1" DRY_RUN="$2" VERSION_STATUS="${3:-0}" \
        INSPECT_STATUS="${4:-1}" MC_RELEASE_VERSION=2.13.0 MC_RELEASE_TAG=2.13.0 \
        MC_RELEASE_NOTES_FILE= bash "$SCRIPT" > "$WORK/output" 2>&1; then
        STATUS=0
    else
        STATUS=$?
    fi
}
fail() { cat "$WORK/output" >&2; echo "FAIL: $*" >&2; exit 1; }

for version in 0.7.0 0.9.9 0.28.2; do
    for dry in 0 1; do
        run "$version" "$dry"
        [[ "$STATUS" != 0 ]] || fail "accepted $version"
        grep -q 'npm install -g clawhub@latest' "$WORK/output" || fail 'missing upgrade guidance'
        [[ "$(cat "$CALLS")" == --cli-version ]] || fail 'old CLI reached inspect/publish'
    done
done
for version in '' unknown '0.28' '0.28.3-beta.1' $'0.28.3\nnoise'; do
    run "$version" 1
    [[ "$STATUS" != 0 ]] || fail "accepted unparseable version $version"
    grep -q 'Unrecognized' "$WORK/output" || fail 'missing parse diagnostic'
    [[ "$(cat "$CALLS")" == --cli-version ]] || fail 'unparseable version reached inspect/publish'
done
run 0.28.3 1 1
[[ "$STATUS" != 0 ]] || fail 'ignored version command failure'
grep -q 'Could not read' "$WORK/output" || fail 'missing command failure diagnostic'
[[ "$(cat "$CALLS")" == --cli-version ]] || fail 'failed version reached inspect/publish'

# Simulate an absent executable without depending on the host installation.
command() {
    if [[ "$*" == '-v clawhub' ]]; then return 1; fi
    builtin command "$@"
}
export -f command
run 0.28.3 1
[[ "$STATUS" != 0 && ! -s "$CALLS" ]] || fail 'missing executable reached CLI'
grep -q 'clawhub not found' "$WORK/output" || fail 'missing install diagnostic'
unset -f command

for version in 0.28.3 0.28.4 0.29.0 0.100.0 1.0.0; do
    for dry in 0 1; do
        run "$version" "$dry"
        [[ "$STATUS" == 0 ]] || fail "rejected $version"
        grep -q 'inspect swifttext --version 2.13.0 --json' "$CALLS" || fail 'missing inspect'
        grep -q -- '--no-input publish .* --slug swifttext --name SwiftText --version 2.13.0' "$CALLS" || fail 'missing publish arguments'
        if [[ "$dry" == 1 ]]; then
            grep -q -- '--dry-run$' "$CALLS" || fail 'dry run could publish'
        elif grep -q -- '--dry-run' "$CALLS"; then
            fail 'normal publish became dry run'
        fi
        run "$version" "$dry" 0 0
        [[ "$STATUS" == 0 ]] || fail 'already-published version failed'
        ! grep -q publish "$CALLS" || fail 'already-published version republished'
        grep -q 'already has swifttext 2.13.0' "$WORK/output" || fail 'missing skip message'
    done
done
echo 'ClawHub publishing preflight regression checks passed (offline).'
