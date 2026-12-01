#!/bin/bash
# Publishes the version in Resources/Info.plist as a GitHub Release with a
# signed, notarized installer. Every installed Obexis checks the repository's
# latest release and offers the update.
#
# Before running: raise CFBundleShortVersionString in Resources/Info.plist and
# commit. Needs the Developer ID certificates, the notarytool profile
# (NOTARY_PROFILE, default "obexis-notary") and `gh` signed in.
#
# Usage: scripts/release.sh ["release notes"]
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
TAG="v$VERSION"
NOTES="${1:-}"

if [ -n "$(git status --porcelain)" ]; then
  echo "Commit or stash your changes first; a release is built from a clean checkout." >&2
  exit 1
fi
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || gh release view "$TAG" >/dev/null 2>&1; then
  echo "$TAG already exists. Raise CFBundleShortVersionString in Resources/Info.plist." >&2
  exit 1
fi

NOTARY_PROFILE="${NOTARY_PROFILE:-obexis-notary}" scripts/build-pkg.sh
PKG="build/Obexis-$VERSION.pkg"

# Only publish what Gatekeeper accepts as notarized; installed copies refuse anything else.
spctl --assess --type install "$PKG"

git tag -a "$TAG" -m "Obexis $VERSION"
git push origin HEAD "refs/tags/$TAG"
if [ -n "$NOTES" ]; then
  gh release create "$TAG" "$PKG" --title "Obexis $VERSION" --notes "$NOTES"
else
  gh release create "$TAG" "$PKG" --title "Obexis $VERSION" --generate-notes
fi
echo "Published $TAG"
