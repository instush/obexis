#!/bin/bash
# Builds build/Obexis-<version>.pkg, an installer that puts Obexis.app in /Applications.
#
# Signing happens automatically when the keychain has these certificates
# (create them in Xcode > Settings > Accounts > Manage Certificates):
#   "Developer ID Application: …"  signs the app (hardened runtime)
#   "Developer ID Installer: …"    signs the .pkg
# Set NOTARY_PROFILE=<name> (saved with `xcrun notarytool store-credentials <name>`)
# to also notarize and staple. The installer then opens on any Mac without warnings.
#
# Usage: [NOTARY_PROFILE=obexis-notary] scripts/build-pkg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

identity() { security find-identity -v | grep -o "\"$1: [^\"]*\"" | head -1 | tr -d '"' || true; }
SIGN_APP="${SIGN_APP:-$(identity "Developer ID Application")}"
SIGN_PKG="${SIGN_PKG:-$(identity "Developer ID Installer")}"

scripts/build-app.sh release

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
WORK="build/pkg"
rm -rf "$WORK"
mkdir -p "$WORK/root/Applications"
ditto build/Obexis.app "$WORK/root/Applications/Obexis.app"
xattr -cr "$WORK/root" 2>/dev/null || true   # drop Finder/quarantine metadata

if [ -n "$SIGN_APP" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_APP" "$WORK/root/Applications/Obexis.app"
fi
codesign --verify --deep --strict "$WORK/root/Applications/Obexis.app"

# Install exactly to /Applications. Without this, Installer "relocates" the
# app to wherever another copy with the same bundle ID already lives.
pkgbuild --analyze --root "$WORK/root" "$WORK/component.plist" >/dev/null
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$WORK/component.plist"

pkgbuild --root "$WORK/root" \
  --component-plist "$WORK/component.plist" \
  --scripts installer/scripts \
  --identifier app.obexis.Obexis \
  --version "$VERSION" \
  --install-location / \
  "$WORK/Obexis-component.pkg" >/dev/null

sed "s/__VERSION__/$VERSION/" installer/distribution.xml > "$WORK/distribution.xml"
OUT="build/Obexis-$VERSION.pkg"
rm -f "$OUT"
productbuild --distribution "$WORK/distribution.xml" \
  --resources installer/resources \
  --package-path "$WORK" \
  ${SIGN_PKG:+--sign "$SIGN_PKG"} \
  "$OUT" >/dev/null
rm -rf "$WORK"

if [ -n "${NOTARY_PROFILE:-}" ]; then
  if [ -z "$SIGN_APP" ] || [ -z "$SIGN_PKG" ]; then
    echo "Notarizing needs both Developer ID Application and Developer ID Installer certificates." >&2
    exit 1
  fi
  xcrun notarytool submit "$OUT" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$OUT"
fi

echo "Installer $(pwd)/$OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
echo "  app:  ${SIGN_APP:-ad-hoc signed (no Developer ID Application certificate)}"
echo "  pkg:  ${SIGN_PKG:-unsigned (no Developer ID Installer certificate)}"
echo "  notarized: $([ -n "${NOTARY_PROFILE:-}" ] && echo yes || echo no)"
