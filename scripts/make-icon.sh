#!/usr/bin/env bash
# Renders assets/icon-master.svg into assets/AppIcon.icns (bundled by
# scripts/make-app.sh) and the site's icon images. Run after editing the SVG
# and commit the outputs. Needs rsvg-convert (brew install librsvg) and
# iconutil (Xcode command line tools).
set -euo pipefail
cd "$(dirname "$0")/.."

SVG=assets/icon-master.svg
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SET="$TMP/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  rsvg-convert -w "$s" -h "$s" "$SVG" -o "$SET/icon_${s}x${s}.png"
  rsvg-convert -w $((s * 2)) -h $((s * 2)) "$SVG" -o "$SET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$SET" -o assets/AppIcon.icns

mkdir -p site/img
cp "$SVG" site/img/icon.svg
rsvg-convert -w 32 -h 32 "$SVG" -o site/img/favicon-32.png
rsvg-convert -w 180 -h 180 "$SVG" -o site/img/apple-touch-icon.png
rsvg-convert -w 256 -h 256 "$SVG" -o site/img/app-icon.png
echo "wrote assets/AppIcon.icns and site/img icons"
