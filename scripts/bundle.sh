#!/bin/bash
# Builds Sail in release mode and wraps it as build/Sail.app (ad-hoc signed, no developer account).
#   scripts/bundle.sh            build the app
#   scripts/bundle.sh --install  also copy it to /Applications
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="0.2.0"
BUNDLE_ID="io.github.purabola.sail"
APP="build/Sail.app"

# No build folder (and so no account name) in the binary.
FLAGS=(-Xswiftc -file-prefix-map -Xswiftc "$PWD=.")
swift build -c release "${FLAGS[@]}"
BIN="$(swift build -c release "${FLAGS[@]}" --show-bin-path)/Sail"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Sail"
cp "$(dirname "$BIN")/SailWatch" "$APP/Contents/MacOS/SailWatch"  # focus watcher (PLAN.md 70)
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"  # made by scripts/make-icon.swift

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>          <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>                <string>Sail</string>
    <key>CFBundleDisplayName</key>         <string>Sail</string>
    <key>CFBundleExecutable</key>          <string>Sail</string>
    <key>CFBundleIconFile</key>            <string>AppIcon</string>
    <key>CFBundlePackageType</key>         <string>APPL</string>
    <key>CFBundleShortVersionString</key>  <string>${VERSION}</string>
    <key>CFBundleVersion</key>             <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>      <string>15.4</string>
    <key>LSApplicationCategoryType</key>   <string>public.app-category.productivity</string>
    <key>NSPrincipalClass</key>            <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>     <true/>
    <key>NSSupportsAutomaticTermination</key> <false/>
    <!-- Shown by macOS when a site (e.g. a video call) first asks for these. Without them macOS
         blocks access. Sail also asks you per site before allowing it. -->
    <key>NSCameraUsageDescription</key>      <string>Websites you allow can use the camera, for example for video calls.</string>
    <key>NSMicrophoneUsageDescription</key>  <string>Websites you allow can use the microphone, for example for video calls.</string>
    <key>NSScreenCaptureUsageDescription</key>  <string>Websites you allow can see a screen or window you choose, for example to present in a video call.</string>
    <key>NSLocationUsageDescription</key>    <string>Websites you allow can use your location, for example to show where you are on a map.</string>
    <key>NSLocationWhenInUseUsageDescription</key>  <string>Websites you allow can use your location, for example to show where you are on a map.</string>
    <!-- A browser opens http:// pages too. Without this, macOS (App Transport Security) silently
         refuses every plain-http page and redirect, e.g. Schoology's sign-in sending you back to
         http://school-portal.example/callback. Only web content is exempt; Sail's own requests stay https. -->
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoadsInWebContent</key> <true/>
    </dict>
    <!-- Web links: lets Sail be chosen as the default browser. -->
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>     <string>Web site URL</string>
            <key>CFBundleURLSchemes</key>  <array><string>http</string><string>https</string></array>
            <key>LSHandlerRank</key>       <string>Default</string>
        </dict>
        <dict>
            <key>CFBundleURLName</key>     <string>Sail control (PLAN.md 65)</string>
            <key>CFBundleURLSchemes</key>  <array><string>sail</string></array>
            <key>LSHandlerRank</key>       <string>Owner</string>
        </dict>
    </array>
    <!-- Files Sail shows in a tab (Browser.viewableTypes; the self-test checks they match): offered
         in Finder's Open With and accepted on the Dock icon, never made the default app for them. -->
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>    <string>Viewable file</string>
            <key>CFBundleTypeRole</key>    <string>Viewer</string>
            <key>LSHandlerRank</key>       <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
                <string>public.html</string>
                <string>public.svg-image</string>
                <string>public.png</string>
                <string>public.jpeg</string>
                <string>com.compuserve.gif</string>
                <string>org.webmproject.webp</string>
                <string>public.heic</string>
                <string>public.heif</string>
                <string>com.microsoft.bmp</string>
                <string>public.tiff</string>
                <string>com.microsoft.ico</string>
                <string>public.avif</string>
                <string>public.plain-text</string>
                <string>public.json</string>
                <string>public.mpeg-4</string>
                <string>com.apple.quicktime-movie</string>
                <string>public.mp3</string>
                <string>public.mpeg-4-audio</string>
                <string>com.microsoft.waveform-audio</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Signing. macOS ties keychain "Always Allow" answers to the app's signing identity.
# - With the self-signed certificate "Sail Local Signing" in your login keychain (see PLAN.md),
#   the identity stays the same across rebuilds, so keychain approvals stick.
# - Without it, an ad-hoc signature is used: it changes on every build, so macOS asks again.
SIGN_ID="Sail Local Signing"
if security find-identity -p codesigning 2>/dev/null | grep -q "\"$SIGN_ID\""; then
    IDENTITY="$SIGN_ID"
else
    echo "Note: '$SIGN_ID' certificate not found; using ad-hoc signing (keychain prompts will repeat after each build)."
    IDENTITY="-"
fi
# codesign rejects Finder metadata/extended attributes. The project lives in iCloud's Documents
# folder (.nosync keeps it from uploading), and the File Provider daemon sometimes puts them back
# between clearing and signing, so try a few times.
for attempt in 1 2 3; do
    xattr -cr "$APP"
    # Nested code is signed first, or the app's signature doesn't cover it.
    codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID.watch" --timestamp=none "$APP/Contents/MacOS/SailWatch" 2>/dev/null || true
    if codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" --timestamp=none "$APP" 2>/dev/null; then break; fi
    [[ $attempt == 3 ]] && { codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" --timestamp=none "$APP"; exit 1; }
done
codesign --verify "$APP"

echo "Built $APP ($(du -sh "$APP" | cut -f1))"

if [[ "${1:-}" == "--install" ]]; then
    rm -rf /Applications/Sail.app
    cp -R "$APP" /Applications/Sail.app
    echo "Installed /Applications/Sail.app"
fi
