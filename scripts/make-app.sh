#!/usr/bin/env bash
# Builds dist/CCSessionDoctor.app (menubar only, no Dock icon) with ccsd inside it.
# Ad-hoc signed unless SIGN_IDENTITY names a Developer ID Application identity
# (release.sh sets it), which also turns on the hardened runtime notarization needs.
# Usage: [SIGN_IDENTITY=...] scripts/make-app.sh [--open]
set -euo pipefail
cd "$(dirname "$0")/.."

# AppKit picks old or current behaviour by the SDK the binary records. SwiftPM records the deployment target (15.0)
# there instead of the SDK, which runs the app in a compatibility mode where the details pane's scroll view takes the
# toolbar inset twice and its buttons ignore clicks. Record the real SDK.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
for product in CCSessionDoctor ccsd; do
  swift build -c release --product "$product" \
    -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker "$SDK_VERSION"
done
BIN="$(swift build -c release --show-bin-path)/CCSessionDoctor"
CLI="$(swift build -c release --show-bin-path)/ccsd"
STAMPED="$(vtool -show-build "$BIN" | awk '$1 == "sdk" { print $2 }')"
if [ "$STAMPED" != "$SDK_VERSION" ]; then
  echo "error: $BIN records SDK $STAMPED, built with SDK $SDK_VERSION" >&2
  exit 1
fi
# The one version string lives in the code (ccsd and the MCP server report it too).
VERSION="$(sed -n 's/.*static let value = "\(.*\)".*/\1/p' Sources/SessionMonitorCore/Version.swift)"
[ -n "$VERSION" ] || { echo "error: no version in Sources/SessionMonitorCore/Version.swift" >&2; exit 1; }
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
APP="dist/CCSessionDoctor.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/CCSessionDoctor"
# The CLI and MCP server ride along, signed with the app: one download, one notarization.
cp "$CLI" "$APP/Contents/MacOS/ccsd"
# Rendered from assets/icon-master.svg by scripts/make-icon.sh.
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>CCSessionDoctor</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>dev.dv.ccsessiondoctor.CCSessionDoctor</string>
  <key>CFBundleName</key><string>CC Session Doctor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <!-- Update notifications stay on screen until dismissed (a banner would slide away). -->
  <key>NSUserNotificationAlertStyle</key><string>alert</string>
</dict>
</plist>
PLIST
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [ "$SIGN_IDENTITY" = "-" ]; then
  codesign --force --sign - "$APP/Contents/MacOS/ccsd" >/dev/null
  codesign --force --sign - "$APP" >/dev/null
else
  # Inner executable first, then the bundle; hardened runtime and a secure timestamp for notarization.
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP/Contents/MacOS/ccsd"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
  codesign --verify --strict --deep "$APP"
fi
echo "built $APP (${VERSION} build ${BUILD}, signed: ${SIGN_IDENTITY})"

if [ "${1:-}" = "--open" ]; then
  # Quit a running copy by bundle id and wait for it: never kill by process name.
  osascript -e 'tell application id "dev.dv.ccsessiondoctor.CCSessionDoctor" to quit' 2>/dev/null || true
  for _ in $(seq 1 20); do
    pgrep -u "$(id -u)" -f '[C]CSessionDoctor.app/Contents/MacOS/CCSessionDoctor' >/dev/null || break
    sleep 0.25
  done
  # Opening while the old copy still runs would only bring that copy forward.
  if pgrep -u "$(id -u)" -f '[C]CSessionDoctor.app/Contents/MacOS/CCSessionDoctor' >/dev/null; then
    echo "the running CCSessionDoctor did not quit; quit it and open $APP" >&2
    exit 1
  fi
  open "$APP"
fi
