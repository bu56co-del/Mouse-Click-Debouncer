#!/bin/bash
# Assembles ClickGuard.app from the SwiftPM build.
#
# Why a script instead of an Xcode project: an app bundle is just a directory
# layout (binary + Info.plist + signature). SwiftPM builds the binary; this
# script does the folding. One build system for CLI, app, and CI — and no
# .xcodeproj to keep in sync with Package.swift.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "Building ClickGuardApp (release)…"
swift build -c release --product ClickGuardApp

# Version from the single source of truth in Config.swift. Tolerates
# trailing comments/whitespace; refuses to build a bundle with an unknown
# version (a silent skip here would ship a stale Info.plist version).
VERSION=$(sed -n 's/^public let clickGuardVersion = "\([^"]*\)".*$/\1/p' Sources/ClickGuardCore/Config.swift)
if [ -z "$VERSION" ]; then
    echo "ERROR: could not extract clickGuardVersion from Sources/ClickGuardCore/Config.swift" >&2
    exit 1
fi

APP="dist/ClickGuard.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

# CFBundleExecutable is "ClickGuard", so the binary is renamed on copy.
cp .build/release/ClickGuardApp "$APP/Contents/MacOS/ClickGuard"
cp Support/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"

# Ad-hoc signature ("Sign to Run Locally") — all a personal tool needs.
codesign --force --sign - "$APP"

echo
echo "Built $APP (version ${VERSION:-unknown})"
echo "Next steps:"
echo "  1. Move it somewhere stable:   mv $APP /Applications/"
echo "  2. Launch it — a mouse icon appears in the menu bar."
echo "  3. Grant Accessibility when prompted. ClickGuard.app has its OWN"
echo "     entry in System Settings now (separate from your terminal)."
