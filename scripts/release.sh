#!/usr/bin/env bash
# Builds a release of CC Session Doctor: Developer ID signed, notarized and stapled
# .zip and .dmg in dist/<tag>/, built from the pushed tip of main. It ends by printing the
# `gh release create` command, pinned to that commit.
# Usage: scripts/release.sh vX.Y.Z   (must match Sources/SessionMonitorCore/Version.swift)
# NOTARY_PROFILE names a `xcrun notarytool store-credentials` profile (default: the one
# cc-usage-stats uses, same Apple team).
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:?usage: release.sh vX.Y.Z}"
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "!! '$TAG' is not vX.Y.Z" >&2; exit 1; }
VERSION="${TAG#v}"
CODE_VERSION="$(sed -n 's/.*static let value = "\(.*\)".*/\1/p' Sources/SessionMonitorCore/Version.swift)"
if [ "$VERSION" != "$CODE_VERSION" ]; then
  echo "!! $TAG does not match the code's version $CODE_VERSION (Sources/SessionMonitorCore/Version.swift)." >&2
  exit 1
fi
if [ -n "$(git status --porcelain)" ]; then
  echo "!! uncommitted changes; a release is built from a commit." >&2
  git status --short >&2
  exit 1
fi
# The tag gh creates must name the commit these binaries come from: build the pushed tip of main.
git fetch -q origin main
if [ "$(git rev-parse --abbrev-ref HEAD)" != "main" ] || [ "$(git rev-parse HEAD)" != "$(git rev-parse origin/main)" ]; then
  echo "!! build from main at origin/main (pushed), so the release tag matches the binaries." >&2
  exit 1
fi
COMMIT="$(git rev-parse HEAD)"

SUBMIT_DIR=""; STAGING=""
cleanup() {
  if [ -n "$SUBMIT_DIR" ]; then rm -rf "$SUBMIT_DIR"; fi
  if [ -n "$STAGING" ]; then rm -rf "$STAGING"; fi
}
trap cleanup EXIT

NOTARY_PROFILE="${NOTARY_PROFILE:-cc-usage-stats}"
if [ -z "${SIGN_IDENTITY:-}" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
fi
case "$SIGN_IDENTITY" in
  "Developer ID Application: "*) ;;
  *) echo "!! no Developer ID Application identity; a release must be signed and notarized." >&2; exit 1 ;;
esac
# Any failure here (no profile, offline, bad credentials) stops the release: it ships notarized or not at all.
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null

echo "==> Building $TAG"
SIGN_IDENTITY="$SIGN_IDENTITY" scripts/make-app.sh
APP="dist/CCSessionDoctor.app"

notarize() {
  echo "==> Notarizing $1"
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m
}

# Notarize the app, then staple the ticket into it so it opens offline.
SUBMIT_DIR="$(mktemp -d)"
ditto -c -k --keepParent "$APP" "$SUBMIT_DIR/CCSessionDoctor.zip"
notarize "$SUBMIT_DIR/CCSessionDoctor.zip"
xcrun stapler staple "$APP"

OUT="dist/$TAG"
rm -rf "$OUT"; mkdir -p "$OUT"
ZIP="$OUT/CCSessionDoctor-$VERSION.zip"
echo "==> $ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

DMG="$OUT/CCSessionDoctor-$VERSION.dmg"
echo "==> $DMG"
STAGING="$(mktemp -d)"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "CC Session Doctor $VERSION" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null
codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

spctl --assess --type execute --verbose "$APP"
spctl --assess --type open --context context:primary-signature --verbose "$DMG"
(cd "$OUT" && shasum -a 256 ./*.zip ./*.dmg > SHA256SUMS)
echo "==> Done"
ls -lh "$OUT"
echo "==> Publish: gh release create $TAG --target $COMMIT --title $TAG $OUT/*"
