#!/bin/bash
# Builds "Sail Redesign" (PLAN.md §66): a side-by-side copy of this branch that runs next to the
# real Sail without sharing anything with it.
#   scripts/bundle-redesign.sh            build build/Sail Redesign.app
#   scripts/bundle-redesign.sh --install  also copy it to ~/Applications (never /Applications/Sail.app)
#   scripts/bundle-redesign.sh --install --fresh   and empty its test state first
#
# How it stays apart from the real Sail:
# - Its own bundle id (io.github.purabola.sail.redesign): its own preferences, its own WebKit folders.
# - No URL schemes and no document types: it can't become the default browser, and sail:// voice
#   commands still go to the real Sail.
# - SAIL_STATE_DIR (via LSEnvironment) points at its own empty folder, so it never reads
#   ~/Library/Application Support/Sail. That also makes it a test store: no Keychain for the
#   password vault, web data kept in memory only (sign-ins end when it quits), and
#   downloads go into that folder instead of ~/Downloads.
# - Browser.init gives this bundle id a memory-only Gmail sign-in and points the Messages/Mail code
#   reader at the state folder, so it never reads the Keychain, Messages or Mail.
# - Ad-hoc signed, so it never shares the "Sail Local Signing" identity's Keychain approvals.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="0.1.0-redesign"
BUNDLE_ID="io.github.purabola.sail.redesign"
NAME="Sail Redesign"
APP="build/$NAME.app"
STATE="$HOME/Library/Caches/$BUNDLE_ID/state"

# Its own build folder, so it never races scripts/bundle.sh or another session's build.
SCRATCH=".build-redesign"
swift build -c release --scratch-path "$SCRATCH"
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)/Sail"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Sail"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>          <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>                <string>${NAME}</string>
    <key>CFBundleDisplayName</key>         <string>${NAME}</string>
    <key>CFBundleExecutable</key>          <string>Sail</string>
    <key>CFBundleIconFile</key>            <string>AppIcon</string>
    <key>CFBundlePackageType</key>         <string>APPL</string>
    <key>CFBundleShortVersionString</key>  <string>${VERSION}</string>
    <key>CFBundleVersion</key>             <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>      <string>15.4</string>
    <key>NSPrincipalClass</key>            <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>     <true/>
    <key>NSSupportsAutomaticTermination</key> <false/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoadsInWebContent</key> <true/>
    </dict>
    <key>LSEnvironment</key>
    <dict>
        <key>SAIL_STATE_DIR</key>          <string>${STATE}</string>
    </dict>
    <!-- Deliberately no CFBundleURLTypes (http, https, sail) and no CFBundleDocumentTypes. -->
</dict>
</plist>
PLIST

for attempt in 1 2 3; do
    xattr -cr "$APP"
    if codesign --force --sign - --identifier "$BUNDLE_ID" --timestamp=none "$APP" 2>/dev/null; then break; fi
    [[ $attempt == 3 ]] && { codesign --force --sign - --identifier "$BUNDLE_ID" --timestamp=none "$APP"; exit 1; }
done
codesign --verify "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1))"

if [[ " $* " == *" --install "* ]]; then
    if [[ " $* " == *" --fresh "* ]]; then rm -rf "$STATE"; fi
    mkdir -p "$STATE"
    DEST="$HOME/Applications/$NAME.app"
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    # Make sure Launch Services reads the new Info.plist (no URL schemes registered).
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" || true
    echo "Installed $DEST (state: $STATE)"
fi
