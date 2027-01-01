#!/bin/bash
# Builds the friends-and-family DMG (PLAN.md §67): build/Sail-<version>.dmg with Sail.app, an
# Applications shortcut and "First open.txt".
#   scripts/release.sh                  universal (Apple Silicon + Intel, joined with lipo; ~2 more minutes)
#   scripts/release.sh --apple-silicon  Apple Silicon only
#
# What makes it the friends build: Info.plist gets SailEdition = friends (Edition.swift), so
# Gmail codes, Claude in Focus without a CLI and sail:// commands are off, and the sail://
# scheme is left out of the plist. scripts/bundle.sh is unchanged and still makes the owner's build.
#
# Help › Report a Problem… writes to SAIL_REPORT_ADDRESS, from the environment or from
# scripts/release.local (gitignored), e.g.  SAIL_REPORT_ADDRESS="you@example.com"
# It goes into the app's Info.plist only; this script never prints it. Without one (the published
# build) the menu item and its part of the guide are left out.
#
# Signed with "Sail Local Signing" (the same identity as bundle.sh, made by
# scripts/make-signing-cert.sh): one stable identity for every DMG. macOS still
# asks for the Keychain once after each new build: without a Team ID it approves builds by code hash.
# No Developer ID, no notarization: testers open each new DMG's Sail once with System Settings ›
# Open Anyway.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="0.2.0"
BUILD="${SAIL_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
BUNDLE_ID="io.github.purabola.sail"
SIGN_ID="Sail Local Signing"
MIN_MACOS="15.4"
UNIVERSAL=1
[[ "${1:-}" == "--apple-silicon" ]] && UNIVERSAL=0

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
    echo "       A release must use it, so every DMG has the same identity." >&2
    exit 1
fi

# 1. The owner's build (Info.plist, icon), unchanged, then a copy to turn into the friends build.
scripts/bundle.sh
rm -rf "$OUT"
mkdir -p "$OUT"
cp -R build/Sail.app "$APP"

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

# 3. Sign (codesign rejects Finder metadata; the File Provider daemon sometimes puts it back).
for attempt in 1 2 3; do
    xattr -cr "$APP"
    codesign --force --sign "$SIGN_ID" --identifier "$BUNDLE_ID.watch" --timestamp=none "$APP/Contents/MacOS/SailWatch" 2>/dev/null || true
    if codesign --force --sign "$SIGN_ID" --identifier "$BUNDLE_ID" --timestamp=none "$APP" 2>/dev/null; then break; fi
    [[ $attempt == 3 ]] && { codesign --force --sign "$SIGN_ID" --identifier "$BUNDLE_ID" --timestamp=none "$APP"; exit 1; }
done
codesign --verify --deep --strict "$APP"

# 4. The DMG: Sail.app, an Applications shortcut, the first-open guide.
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/Sail.app"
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
4. Sail opens. Each new Sail DMG needs steps 2 and 3 once more the first time you open it
   (macOS checks every new download); after that it opens normally.

The first time Sail saves a password, macOS asks to let Sail use your keychain: click Always
Allow. After you install a new version, macOS may ask once more. Click Always Allow again.

${REPORT_GUIDE}Updates: get the new DMG from https://github.com/Purabola/Sail/releases. Quit Sail, drag the new
Sail onto Applications, choose Replace, then open it with steps 2 and 3 again. Your tabs, Spaces
and passwords stay.
GUIDE
rm -f "$DMG"
for attempt in 1 2 3; do
    xattr -cr "$STAGE/Sail.app" "$STAGE/First open.txt" 2>/dev/null || true
    if hdiutil create -quiet -volname "Sail $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"; then break; fi
    [[ $attempt == 3 ]] && exit 1
    sleep 2
done
hdiutil verify -quiet "$DMG"

echo "Built $DMG ($(du -h "$DMG" | cut -f1)): Sail $VERSION ($BUILD), friends edition, $ARCHS"
echo "Signed with: $SIGN_ID. Report address: $REPORT"
