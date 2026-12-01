#!/bin/bash
# Builds build/Obexis.app (universal: Apple Silicon + Intel, ad-hoc signed)
# and build/Obexis.zip for copying to another Mac.
# Usage: scripts/build-app.sh [debug|release]   (default: release)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
ARCHS=(--arch arm64 --arch x86_64)
swift build -c "$CONFIG" "${ARCHS[@]}"
BIN_DIR="$(swift build -c "$CONFIG" "${ARCHS[@]}" --show-bin-path)"

APP="build/Obexis.app"
rm -rf "$APP" build/Obexis.zip
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Obexis" "$APP/Contents/MacOS/Obexis"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Build number = number of commits, so every release build is distinct.
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD 2>/dev/null || echo 1)" "$APP/Contents/Info.plist"
cp -R ChromeExtension "$APP/Contents/Resources/ChromeExtension"
# Fingerprint the extension's files so the copy running in Chrome can tell when
# Obexis has brought a changed one, and reload itself (see background.js).
EXT_HASH=$(cd ChromeExtension && find . -type f ! -name .DS_Store -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-8)
EXT_HASH="$EXT_HASH" perl -0pi -e 's/("version":\s*"([^"]+)",)/$1\n  "version_name": "$2 build $ENV{EXT_HASH}",/' \
  "$APP/Contents/Resources/ChromeExtension/manifest.json"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

codesign --force --sign - --timestamp=none "$APP" >/dev/null
ditto -c -k --keepParent "$APP" build/Obexis.zip

echo "Built $(pwd)/$APP ($(lipo -archs "$APP/Contents/MacOS/Obexis"))"
echo "Zip   $(pwd)/build/Obexis.zip"
