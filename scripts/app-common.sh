# Shared by bundle.sh, bundle-redesign.sh and release.sh (sourced, not run).

# embed_sparkle <app> <SwiftPM scratch path>: the app links Sparkle.framework, so without it the app
# doesn't launch. That doesn't turn updates on: only the keys release.sh adds to Info.plist do.
embed_sparkle() {
    local from="$2/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
    local to="$1/Contents/Frameworks/Sparkle.framework"
    [[ -d "$from" ]] || { echo "error: no Sparkle.framework in $2 (swift build unpacks it there)." >&2; return 1; }
    mkdir -p "$1/Contents/Frameworks"
    rm -rf "$to"
    ditto "$from" "$to"   # keeps the symlinks; a framework without them fails codesign
    # Only sandboxed apps use these (sparkle-project.org/documentation/sandboxing, "Removing XPC Services").
    rm -rf "$to/XPCServices" "$to/Versions/B/XPCServices"
}

# sign_nested_then_app <app> <identity> <bundle id>: inside-out, or the outer signature doesn't cover
# the inner code. Never --deep: it would give every part the app's own options. Sparkle's parts get
# the flags from its docs, and no entitlements. The app itself must NOT get --options runtime: without
# an Apple team, macOS would then refuse to load Sparkle.framework and Sail wouldn't launch.
sign_nested_then_app() {
    local app="$1" identity="$2" id="$3" part
    local sparkle="$app/Contents/Frameworks/Sparkle.framework"
    for part in "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle"; do
        codesign --force --sign "$identity" --options runtime --timestamp=none "$part" || return 1
    done
    if [[ -f "$app/Contents/MacOS/SailWatch" ]]; then
        codesign --force --sign "$identity" --identifier "$id.watch" --timestamp=none "$app/Contents/MacOS/SailWatch" || return 1
    fi
    codesign --force --sign "$identity" --identifier "$id" --timestamp=none "$app"
}

# sign_app <app> <identity> <bundle id>. codesign rejects Finder metadata/extended attributes, and the
# File Provider daemon sometimes puts them back between clearing and signing, so try a few times.
sign_app() {
    local attempt
    for attempt in 1 2 3; do
        xattr -cr "$1"
        if [[ $attempt == 3 ]]; then
            sign_nested_then_app "$@" || return 1
        elif sign_nested_then_app "$@" 2>/dev/null; then
            break
        fi
    done
    codesign --verify --deep --strict "$1"   # --deep is fine for checking, only not for signing
}
