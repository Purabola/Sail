#!/bin/bash
# Refuses a release that friends' Macs would not see as newer than the one they have. Sparkle compares
# build numbers (CFBundleVersion), so the build must be above every build in the live feed.
#   scripts/check-release-version.sh <version> <build>
# release.sh runs it before building and appcast.sh again before you publish.
#
# - Feed there: build and version must both be higher (the version names the tag v<version>).
# - HTTP 404: no release has a feed yet, so this is the first one. It must be above
#   LAST_BUILD_WITHOUT_UPDATES (app-info.sh).
# - Anything else (no network, a server error, a page that isn't a feed): stops. It never guesses.
# SAIL_FEED_CHECK_URL reads another feed instead, for tests only.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/app-info.sh

NEW_VERSION="${1:?usage: check-release-version.sh <version> <build>}"
NEW_BUILD="${2:?usage: check-release-version.sh <version> <build>}"
URL="${SAIL_FEED_CHECK_URL:-$FEED_URL}"
[[ "$URL" == "$FEED_URL" ]] || echo "note: checking against $URL (SAIL_FEED_CHECK_URL), not the live feed."

fail() { echo "error: $*" >&2; exit 1; }
[[ "$NEW_VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "version '$NEW_VERSION' must be numbers and dots."
[[ "$NEW_BUILD" =~ ^[1-9][0-9]*$ ]] || fail "build number '$NEW_BUILD' must be a whole number."

FEED="$(mktemp -t sail-feed)"
trap 'rm -f "$FEED"' EXIT
if ! STATUS="$(curl -sSL --connect-timeout 15 --max-time 60 --retry 2 -o "$FEED" -w '%{http_code}' "$URL")"; then
    fail "could not reach the update feed, so the build number can't be checked. Try again when online: $URL"
fi

if [[ "$STATUS" == 404 ]]; then
    # The newest release must still be the last one without updates. Otherwise a feed is missing, and
    # with it the live build number.
    if [[ "$URL" == "$FEED_URL" ]]; then
        LATEST="$(curl -sS --connect-timeout 15 --max-time 60 -o /dev/null -w '%{redirect_url}' "https://github.com/$UPDATE_REPO/releases/latest")" ||
            fail "could not reach GitHub to see which release is the newest. Try again when online."
        [[ "${LATEST##*/}" == "$LAST_TAG_WITHOUT_UPDATES" ]] ||
            fail "the newest release (${LATEST##*/}) has no appcast.xml, so friends can't update and the build number can't be checked. Add its appcast.xml first."
    fi
    echo "No update feed is published yet (HTTP 404): treating this as the first release with updates."
    echo "If a release with updates is already out, stop: its appcast.xml is missing from the Latest release."
    (( NEW_BUILD > LAST_BUILD_WITHOUT_UPDATES )) ||
        fail "build $NEW_BUILD is not above $LAST_BUILD_WITHOUT_UPDATES, the last DMG without updates. Commit first, or set SAIL_BUILD."
    echo "Build $NEW_BUILD is above $LAST_BUILD_WITHOUT_UPDATES: OK."
    exit 0
fi
[[ "$STATUS" == 200 ]] || fail "the update feed answered HTTP $STATUS, so the build number can't be checked: $URL"

# The highest build and version in the feed. One value at a time: xmllint can run several together.
xpath() { xmllint --nonet --xpath "$1" "$FEED" 2>/dev/null || fail "the update feed is not valid XML: $URL"; }
ITEMS="$(xpath 'count(/rss/channel/item)')"
[[ "$ITEMS" =~ ^[1-9][0-9]*$ ]] || fail "the update feed has no releases in it: $URL"
TOP_BUILD=0
TOP_VERSION=0
for ((i = 1; i <= ITEMS; i++)); do
    B="$(xpath "string(/rss/channel/item[$i]/*[local-name()='version'])")"
    V="$(xpath "string(/rss/channel/item[$i]/*[local-name()='shortVersionString'])")"
    [[ "$B" =~ ^[1-9][0-9]*$ && "$V" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "the update feed has a release without a usable build and version: $URL"
    if (( B > TOP_BUILD )); then TOP_BUILD=$B; fi
    TOP_VERSION="$(printf '%s\n%s\n' "$TOP_VERSION" "$V" | sort -V | tail -1)"
done

(( NEW_BUILD > TOP_BUILD )) ||
    fail "build $NEW_BUILD is not above $TOP_BUILD, the newest in the feed, so Sail would not offer it. Commit first, or set SAIL_BUILD."
[[ "$NEW_VERSION" != "$TOP_VERSION" && "$(printf '%s\n%s\n' "$TOP_VERSION" "$NEW_VERSION" | sort -V | tail -1)" == "$NEW_VERSION" ]] ||
    fail "version $NEW_VERSION is not above $TOP_VERSION, the newest in the feed. Raise VERSION in scripts/app-info.sh."
echo "Version $NEW_VERSION ($NEW_BUILD) is above the newest in the feed, $TOP_VERSION ($TOP_BUILD): OK."
