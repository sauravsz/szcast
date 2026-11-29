#!/bin/bash
# Build a signed szcast.app into build/szcast-<version>.dmg. Usage: build-dmg.sh [version]
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
IDENTITY="Szcast Self-Signed"
DERIVED="build/DerivedData"

if ! security find-identity -p codesigning | grep -q "$IDENTITY"; then
    echo "✗ '$IDENTITY' code-signing identity not found — create it once (docs/signing.md)." >&2
    exit 1
fi

echo "▸ Building signed szcast.app (Release)…"
xcodebuild -project Szcast.xcodeproj -scheme Szcast -configuration Release \
    -derivedDataPath "$DERIVED" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" OTHER_CODE_SIGN_FLAGS="--timestamp=none" \
    ${1:+MARKETING_VERSION="$1"} \
    build

APP="$DERIVED/Build/Products/Release/szcast.app"

if [ -f "szcast/Resources/szcast.icns" ]; then
    echo "▸ Injecting brand icon szcast.icns and AppIcon.icns…"
    cp "szcast/Resources/szcast.icns" "$APP/Contents/Resources/szcast.icns"
    cp "szcast/Resources/szcast.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

if [ -d "szcast/Resources/Packs" ]; then
    echo "▸ Injecting vocabulary packs…"
    mkdir -p "$APP/Contents/Resources/Packs"
    cp -R szcast/Resources/Packs/*.json "$APP/Contents/Resources/Packs/"
fi

if [ -f "szcast/Resources/llama-server" ]; then
    echo "▸ Injecting bundled llama-server…"
    cp "szcast/Resources/llama-server" "$APP/Contents/Resources/llama-server"
    chmod +x "$APP/Contents/Resources/llama-server"
fi

if [ -f "$APP/Contents/Resources/llama-server" ]; then
    echo "▸ Signing bundled llama-server…"
    codesign -f -s "$IDENTITY" --options runtime --timestamp=none "$APP/Contents/Resources/llama-server"
fi

# Preserve Xcode's hardened runtime and entitlements when re-sealing after resource injection.
codesign -f -s "$IDENTITY" --options runtime --entitlements "szcast/Szcast.entitlements" --timestamp=none "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/szcast-${VERSION}.dmg"

echo "▸ Packaging ${DMG}"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
diskutil image create from "$STAGE" --format UDZO --volumeName "szcast" "$DMG" >/dev/null
rm -rf "$STAGE"

ZIP="build/szcast-${VERSION}.zip"
echo "▸ Packaging ${ZIP}"
rm -f "$ZIP"
ditto -c -k --keepParent --sequesterRsrc "$APP" "$ZIP"

echo "✓ $DMG"
echo "✓ $ZIP"