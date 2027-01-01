#!/bin/bash
# Builds the friends-and-family DMG (PLAN.md §67): build/Sail-<version>.dmg with Sail.app, an
# Applications shortcut and "First open.txt".
#   scripts/release.sh                  universal (Apple Silicon + Intel, joined with lipo; ~2 more minutes)
#   scripts/release.sh --apple-silicon  Apple Silicon only
#   scripts/release.sh --no-updates     a DMG that never updates itself (no update key needed, no feed check)
#
# A release, start to finish:
#   1. Raise VERSION in scripts/app-info.sh and commit. The build number is the commit count
#      (SAIL_BUILD=<n> sets another) and must go up every time: it is what Sail compares.
#   2. scripts/release.sh                          this script: the app and the DMG
#   3. SAIL_UPDATE_KEY_ACCOUNT=sail-updates scripts/appcast.sh <notes.md or notes.txt>
#                                                  the signed update, in build/upload/v<version>/
#   4. Run the gh command that appcast.sh prints. Friends' copies of Sail then offer the update.
#
# Updates (Sparkle): Info.plist gets the feed address and the public key in
# scripts/update-public-key.txt (one line, what Sparkle's generate_keys -p prints). That file is safe to
# commit; the private key is in the login Keychain (account sail-updates) and never goes in this folder.
# Without the file this script stops, because a DMG without the key can't be updated from inside Sail later.
#
# What makes it the friends build: Info.plist gets SailEdition = friends (Edition.swift), so
# Gmail codes, Claude in Focus without a CLI and sail:// commands are off, and the sail://
# scheme is left out of the plist. scripts/bundle.sh makes the plain build, without updates.
#
# Help › Report a Problem… writes to SAIL_REPORT_ADDRESS, from the environment or from
# scripts/release.local (gitignored), e.g.  SAIL_REPORT_ADDRESS="you@example.com"
# It goes into the app's Info.plist only; this script never prints it. Without one (the published
# build) the menu item and its part of the guide are left out.
#
# Signed with "Sail Local Signing" (the same identity as bundle.sh, made by
# scripts/make-signing-cert.sh), so every version counts as the same Sail. macOS may still ask for the
# Keychain again after an update: without an Apple team it also remembers the exact build.
# No Developer ID, no notarization: testers open a Sail they got as a DMG once with System Settings ›
# Open Anyway. Later versions install from inside Sail.
set -euo pipefail
cd "$(dirname "$0")/.."

source scripts/app-info.sh    # VERSION, BUNDLE_ID, FEED_URL
source scripts/app-common.sh  # sign_app
BUILD="${SAIL_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
SIGN_ID="Sail Local Signing"
MIN_MACOS="15.4"
UNIVERSAL=1
UPDATES=1
for arg in "$@"; do
    case "$arg" in
        --apple-silicon) UNIVERSAL=0 ;;
        --no-updates) UPDATES=0 ;;
        *) echo "error: unknown option $arg (--apple-silicon, --no-updates)." >&2; exit 1 ;;
    esac
done

OUT="build/release"
APP="$OUT/Sail.app"
STAGE="$OUT/dmg"
DMG="build/Sail-$VERSION.dmg"
PLIST="$APP/Contents/Info.plist"
PB=/usr/libexec/PlistBuddy

if [[ -z "${SAIL_REPORT_ADDRESS:-}" && -f scripts/release.local ]]; then
    # shellcheck disable=SC1091
    source scripts/release.local
fi
if ! security find-identity -p codesigning 2>/dev/null | grep -q "\"$SIGN_ID\""; then
    echo "error: the '$SIGN_ID' certificate isn't in your keychain (scripts/make-signing-cert.sh makes it)." >&2
    echo "       A release must use it, so later versions count as the same Sail." >&2
    exit 1
fi

# The public half of the update key, and a build number friends' Macs will see as newer.
# SAIL_UPDATE_PUBLIC_KEY_FILE reads another key, for tests with a throwaway one.
if [[ $UPDATES == 1 ]]; then
    KEY_FILE="${SAIL_UPDATE_PUBLIC_KEY_FILE:-scripts/update-public-key.txt}"
    [[ "$KEY_FILE" == scripts/update-public-key.txt ]] || echo "note: using the public key in $KEY_FILE, not the real one."
    if [[ ! -f "$KEY_FILE" ]]; then
        echo "error: $KEY_FILE is missing, so this DMG could never update itself." >&2
        echo "       Put the PUBLIC update key in it, or add --no-updates to build without updates." >&2
        exit 1
    fi
    PUBLIC_KEY="$(tr -d '[:space:]' < "$KEY_FILE")"
    if [[ "$(printf '%s' "$PUBLIC_KEY" | base64 -D 2>/dev/null | wc -c | tr -d ' ')" != 32 ]]; then
        echo "error: $KEY_FILE doesn't hold a public update key (one line of base64, 32 bytes)." >&2
        exit 1
    fi
    scripts/check-release-version.sh "$VERSION" "$BUILD"
fi
rm -f "$DMG"   # so a build that fails halfway can't leave an older DMG next to a newer app

# 1. The owner's build (Info.plist, icon), unchanged, then a copy to turn into the friends build.
scripts/bundle.sh
rm -rf "$OUT"
mkdir -p "$OUT"
ditto build/Sail.app "$APP"

if [[ $UNIVERSAL == 1 ]]; then
    swift build -c release --triple "x86_64-apple-macosx$MIN_MACOS" --scratch-path .build-x86 -Xswiftc -file-prefix-map -Xswiftc "$PWD=."
    INTEL="$(swift build -c release --triple "x86_64-apple-macosx$MIN_MACOS" --scratch-path .build-x86 --show-bin-path)/Sail"
    lipo -create "$APP/Contents/MacOS/Sail" "$INTEL" -output "$APP/Contents/MacOS/Sail.universal"
    mv "$APP/Contents/MacOS/Sail.universal" "$APP/Contents/MacOS/Sail"
    lipo -create "$APP/Contents/MacOS/SailWatch" "$(dirname "$INTEL")/SailWatch" -output "$APP/Contents/MacOS/SailWatch.universal"
    mv "$APP/Contents/MacOS/SailWatch.universal" "$APP/Contents/MacOS/SailWatch"
fi
# Debug symbols name the build folder: out.
strip -S "$APP/Contents/MacOS/Sail" "$APP/Contents/MacOS/SailWatch"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/Sail")"
case "$ARCHS" in
    *x86_64*arm64*|*arm64*x86_64*) CHIP="any Mac with macOS $MIN_MACOS or later (Apple Silicon or Intel)" ;;
    arm64) CHIP="a Mac with Apple Silicon (M1 or later) and macOS $MIN_MACOS or later. Intel Macs are not supported" ;;
    *) CHIP="macOS $MIN_MACOS or later ($ARCHS)" ;;
esac

# 2. The friends Info.plist.
$PB -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
$PB -c "Set :CFBundleVersion $BUILD" "$PLIST"
$PB -c "Add :SailEdition string friends" "$PLIST"
if [[ $UPDATES == 1 ]]; then   # Sparkle stays off in a build without these
    $PB -c "Add :SUFeedURL string $FEED_URL" "$PLIST"
    $PB -c "Add :SUPublicEDKey string $PUBLIC_KEY" "$PLIST"
    $PB -c "Add :SUEnableAutomaticChecks bool true" "$PLIST"
    $PB -c "Add :SUAllowsPackageUpdates bool false" "$PLIST"   # only ever an app, never an installer package
fi
# Drop the sail:// scheme (the owner's voice assistant): keep only the web link entry.
COUNT=$($PB -c "Print :CFBundleURLTypes" "$PLIST" | grep -c "CFBundleURLName" || true)
for ((i = COUNT - 1; i >= 0; i--)); do
    if $PB -c "Print :CFBundleURLTypes:$i:CFBundleURLSchemes" "$PLIST" | grep -qx "[[:space:]]*sail"; then
        $PB -c "Delete :CFBundleURLTypes:$i" "$PLIST"
    fi
done
if [[ -n "${SAIL_REPORT_ADDRESS:-}" ]]; then
    $PB -c "Add :SailReportAddress string $SAIL_REPORT_ADDRESS" "$PLIST" >/dev/null
    REPORT="set"
    REPORT_GUIDE="Something wrong? Help › Report a Problem… in Sail opens an email with Sail's version, your
macOS version and Mac model, and the end of Sail's log with web addresses and anything that
looks like a password or code removed. Nothing is sent until you press Send, so read it first
and add what happened.

"
else
    REPORT="not set (no Report a Problem item)"
    REPORT_GUIDE=""
fi

# 3. Sign again, all of it: the plist and lipo steps broke the signatures from bundle.sh.
sign_app "$APP" "$SIGN_ID" "$BUNDLE_ID"

# 4. The DMG: Sail.app, an Applications shortcut, the first-open guide.
if [[ $UPDATES == 1 ]]; then
    # What macOS shows at the first open after an in-app update, in one sentence. Change it here only.
    AFTER_UPDATE="Sail normally opens straight away after an update. If macOS stops it, do step 3 once more."
    UPDATE_GUIDE="Updates: Sail looks for new versions by itself and offers to install them. To look now, choose
Sail › Check for Updates… This works once Sail is in Applications (step 1), not from this window.
Your tabs, Spaces and passwords stay.
$AFTER_UPDATE

If updating inside Sail doesn't work, get the newest DMG from
https://github.com/$UPDATE_REPO/releases/latest
Quit Sail, drag the new Sail onto Applications, Replace, then open it with steps 2 and 3 again."
else
    UPDATE_GUIDE="Updates: a new DMG replaces this one. Quit Sail, drag the new Sail onto Applications, Replace,
then open it with steps 2 and 3 again. Your tabs, Spaces and passwords stay."
fi
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Sail.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/First open.txt" <<GUIDE
Sail $VERSION (build $BUILD): first open

Sail runs on $CHIP.

1. Drag Sail onto the Applications folder in this window.
2. Open Applications and double-click Sail. macOS says it can't check Sail for malicious
   software, because Sail isn't from the App Store or a registered Apple developer. Click Done
   (not Move to Trash).
3. Open System Settings › Privacy & Security. Scroll down to "Sail was blocked to protect your
   Mac" and click Open Anyway, then confirm with your password or Touch ID.
4. Sail opens. A Sail from a new DMG needs steps 2 and 3 once more the first time you open it
   (macOS checks every new download); after that it opens normally.

The first time Sail saves a password, macOS asks to let Sail use your keychain: click Always
Allow. After an update, macOS may ask once more. Click Always Allow again.

${REPORT_GUIDE}$UPDATE_GUIDE
GUIDE
for attempt in 1 2 3; do
    xattr -cr "$STAGE/Sail.app" "$STAGE/First open.txt" 2>/dev/null || true
    if hdiutil create -quiet -volname "Sail $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"; then break; fi
    [[ $attempt == 3 ]] && exit 1
    sleep 2
done
hdiutil verify -quiet "$DMG"

echo "Built $DMG ($(du -h "$DMG" | cut -f1)): Sail $VERSION ($BUILD), friends edition, $ARCHS"
echo "Signed with: $SIGN_ID. Report address: $REPORT"
if [[ $UPDATES == 1 ]]; then
    echo "Updates: on, from $FEED_URL"
    echo "Next: SAIL_UPDATE_KEY_ACCOUNT=sail-updates scripts/appcast.sh <release notes .md or .txt>"
else
    echo "Updates: OFF (--no-updates). Whoever installs this DMG needs a new DMG for every later version."
fi
