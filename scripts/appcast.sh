#!/bin/bash
# Turns the app that scripts/release.sh built into an update: build/upload/v<version>/ with
#   Sail-<version>.zip   what Sail downloads and installs
#   appcast.xml          the feed: version, notes, address, length and EdDSA signature
#   Sail-<version>.dmg   the DMG from release.sh, for people who don't have Sail yet
#
#   SAIL_UPDATE_KEY_ACCOUNT=sail-updates scripts/appcast.sh notes.md
#       The normal way: the private key is in the login Keychain under the account "sail-updates".
#       Its public half is scripts/update-public-key.txt.
#   SAIL_UPDATE_KEY_FILE=<file> scripts/appcast.sh notes.md
#       The private key from a file instead (made with generate_keys -x), for example a backup.
# The notes are Markdown (.md) or plain text (.txt); Sail shows them in the update window.
#
# It checks its own work with the public key inside the app, prints the gh command to run, and
# publishes nothing. It never prints the private key.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/app-info.sh   # BUNDLE_ID, UPDATE_REPO, FEED_URL

fail() { echo "error: $*" >&2; exit 1; }
APP="build/release/Sail.app"
TOOLS=".build/artifacts/sparkle/Sparkle/bin"
PB=/usr/libexec/PlistBuddy
SIGN_ID="Sail Local Signing"

NOTES="${1:-}"
case "$NOTES" in *.md|*.txt) ;; *) fail "usage: scripts/appcast.sh <release notes .md or .txt>" ;; esac
grep -q '[^[:space:]]' "$NOTES" 2>/dev/null || fail "$NOTES is missing or empty."

# The private key: exactly one place, never guessed.
KEY_FILE="${SAIL_UPDATE_KEY_FILE:-}"
KEY_ACCOUNT="${SAIL_UPDATE_KEY_ACCOUNT:-}"
if [[ -n "$KEY_FILE" && -z "$KEY_ACCOUNT" ]]; then
    [[ -f "$KEY_FILE" ]] || fail "SAIL_UPDATE_KEY_FILE: no such file."
    KEY_DIR="$(cd "$(dirname "$KEY_FILE")" && pwd -P)"
    if git -C "$KEY_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 &&
       ! git -C "$KEY_DIR" check-ignore -q "$KEY_DIR/$(basename "$KEY_FILE")"; then
        fail "the private key file is in a git folder and not ignored, so it could be committed. Move it out."
    fi
    KEY=(--ed-key-file "$KEY_FILE")
elif [[ -z "$KEY_FILE" && -n "$KEY_ACCOUNT" ]]; then
    KEY=(--account "$KEY_ACCOUNT")
else
    fail "say where the private key is: SAIL_UPDATE_KEY_ACCOUNT=sail-updates (Keychain) or SAIL_UPDATE_KEY_FILE=<file>, one of the two."
fi

# What was built. Everything about the release comes from the app itself.
[[ -d "$APP" ]] || fail "no $APP: run scripts/release.sh first."
plist() { $PB -c "Print :$1" "$APP/Contents/Info.plist" 2>/dev/null; }
APP_ID="$(plist CFBundleIdentifier)"
APP_VERSION="$(plist CFBundleShortVersionString)"
APP_BUILD="$(plist CFBundleVersion)"
[[ "$APP_VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "$APP has no usable version."
TAG="v$APP_VERSION"
OUT="build/upload/$TAG"
rm -rf "$OUT"   # first, so a run that fails below never leaves an older update there to publish
PUBLIC_KEY="$(plist SUPublicEDKey)" || fail "$APP has no update key: it was built with --no-updates."
[[ "$(plist SailEdition)" == friends ]] || fail "$APP is not the friends edition."
[[ "$APP_ID" == "$PUBLISHED_BUNDLE_ID" ]] || fail "$APP is $APP_ID, but friends have $PUBLISHED_BUNDLE_ID."
# Sparkle would install an ad hoc signed app if the update signature is right, and friends' Macs would
# then treat it as another app. So: this exact certificate (by its hash, not its name) and this id.
CERT="$(security find-identity -p codesigning 2>/dev/null | sed -n "s/^ *[0-9]*) \([0-9A-F]\{40\}\) \"$SIGN_ID\".*/\1/p" | head -1)"
[[ -n "$CERT" ]] || fail "the '$SIGN_ID' certificate isn't in your keychain, so the app's signature can't be checked."
signed_by_sail() { codesign --verify --deep --strict -R="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$CERT\"" "$1"; }
signed_by_sail "$APP" || fail "$APP is not signed by '$SIGN_ID' as $BUNDLE_ID. Run scripts/release.sh again."
[[ "$(plist SUFeedURL)" == "$FEED_URL" ]] || fail "$APP reads another feed than $FEED_URL."
if [[ -n "$KEY_FILE" && "$(tr -d '[:space:]' < "$KEY_FILE")" == "$PUBLIC_KEY" ]]; then
    fail "the app contains the PRIVATE key. Don't share this build or commit scripts/update-public-key.txt; make a new key pair."
fi
DMG="build/Sail-$APP_VERSION.dmg"
[[ -f "$DMG" ]] || fail "no $DMG: run scripts/release.sh again."
scripts/check-release-version.sh "$APP_VERSION" "$APP_BUILD"

ARCHIVE="Sail-$APP_VERSION.zip"
DOWNLOADS="https://github.com/$UPDATE_REPO/releases/download/$TAG/"   # this release's own address, never "latest"
WORK="$(mktemp -d -t sail-appcast)"
trap 'rm -rf "$WORK"' EXIT

# Sparkle's own tool writes the feed. It works in an empty folder, so it finds this archive only; the
# notes need the archive's name.
mkdir "$WORK/feed"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/feed/$ARCHIVE"
cp "$NOTES" "$WORK/feed/Sail-$APP_VERSION.${NOTES##*.}"
"$TOOLS/generate_appcast" "${KEY[@]}" --download-url-prefix "$DOWNLOADS" --embed-release-notes \
    --maximum-deltas 0 "$WORK/feed" || fail "generate_appcast failed."

# Check the archive as a friend's Mac gets it: unpacked, signed, and matching the feed.
mkdir "$WORK/check"
ditto -x -k "$WORK/feed/$ARCHIVE" "$WORK/check"
signed_by_sail "$WORK/check/Sail.app" || fail "the app in the archive has a broken or different signature."
swift scripts/verify-appcast.swift "$WORK/feed/appcast.xml" "$WORK/feed/$ARCHIVE" "$WORK/check/Sail.app" "$DOWNLOADS$ARCHIVE"

mkdir -p "$OUT"
cp "$WORK/feed/$ARCHIVE" "$WORK/feed/appcast.xml" "$DMG" "$OUT/"

echo "Ready: $OUT ($APP_ID $APP_VERSION, build $APP_BUILD). Nothing is published yet. To publish:"
echo
echo "  gh release create $TAG --repo $UPDATE_REPO --latest --title \"Sail $APP_VERSION\" --notes-file $(printf '%q' "$NOTES") \\"
echo "      $OUT/Sail-$APP_VERSION.dmg $OUT/$ARCHIVE $OUT/appcast.xml"
