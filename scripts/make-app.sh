#!/usr/bin/env bash
# Builds dist/CCSessionMonitor.app (menubar only, no Dock icon), ad-hoc signed.
# Usage: scripts/make-app.sh [--open]
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product CCSessionMonitor
BIN="$(swift build -c release --show-bin-path)/CCSessionMonitor"
VERSION="0.1.0"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
APP="dist/CCSessionMonitor.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/CCSessionMonitor"
# Rendered from assets/icon-master.svg by scripts/make-icon.sh.
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>CCSessionMonitor</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>local.cc-session-monitor</string>
  <key>CFBundleName</key><string>CC Session Monitor</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null
echo "built $APP (${VERSION} build ${BUILD})"

if [ "${1:-}" = "--open" ]; then
  pkill -x CCSessionMonitor 2>/dev/null || true
  open "$APP"
fi
