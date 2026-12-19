#!/usr/bin/env bash
# Regenerate every platform icon from the one source of truth,
# assets/icons/Desktop.png (1024x1024):
#   assets/icons/mics.png                 512px, generic
#   assets/icons/png/mics-<size>.png      16..1024, Linux hicolor set
#   assets/icons/mics.icns                macOS (iconutil on a Mac;
#                                         ImageMagick elsewhere)
#   macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_<size>.png
# The generated files are committed, so packaging never depends on this
# script having run; run it when Desktop.png changes and commit the
# result. Windows keeps assets/icons/mics.ico (separate toolchain).
set -euo pipefail

cd "$(dirname "$0")/.."
SRC="assets/icons/Desktop.png"
[[ -f "$SRC" ]] || { echo "error: $SRC not found" >&2; exit 1; }

resize() { # $1=size $2=out
  if command -v magick >/dev/null 2>&1; then
    magick "$SRC" -resize "${1}x${1}" "$2"
  elif command -v convert >/dev/null 2>&1; then
    convert "$SRC" -resize "${1}x${1}" "$2"
  elif command -v sips >/dev/null 2>&1; then
    sips -z "$1" "$1" "$SRC" --out "$2" >/dev/null
  else
    echo "error: need ImageMagick (magick/convert) or sips to resize icons." >&2
    exit 1
  fi
}

mkdir -p assets/icons/png
for size in 16 32 48 64 128 256 512 1024; do
  resize "$size" "assets/icons/png/mics-$size.png"
  echo "assets/icons/png/mics-$size.png"
done
cp assets/icons/png/mics-512.png assets/icons/mics.png
echo "assets/icons/mics.png"

APPICON="macos/Runner/Assets.xcassets/AppIcon.appiconset"
if [[ -d "$APPICON" ]]; then
  for size in 16 32 64 128 256 512 1024; do
    cp "assets/icons/png/mics-$size.png" "$APPICON/app_icon_$size.png"
  done
  echo "$APPICON/app_icon_*.png"
fi

if command -v iconutil >/dev/null 2>&1; then
  ICONSET="$(mktemp -d)/mics.iconset"
  mkdir -p "$ICONSET"
  cp assets/icons/png/mics-16.png   "$ICONSET/icon_16x16.png"
  cp assets/icons/png/mics-32.png   "$ICONSET/icon_16x16@2x.png"
  cp assets/icons/png/mics-32.png   "$ICONSET/icon_32x32.png"
  cp assets/icons/png/mics-64.png   "$ICONSET/icon_32x32@2x.png"
  cp assets/icons/png/mics-128.png  "$ICONSET/icon_128x128.png"
  cp assets/icons/png/mics-256.png  "$ICONSET/icon_128x128@2x.png"
  cp assets/icons/png/mics-256.png  "$ICONSET/icon_256x256.png"
  cp assets/icons/png/mics-512.png  "$ICONSET/icon_256x256@2x.png"
  cp assets/icons/png/mics-512.png  "$ICONSET/icon_512x512.png"
  cp assets/icons/png/mics-1024.png "$ICONSET/icon_512x512@2x.png"
  iconutil -c icns "$ICONSET" -o assets/icons/mics.icns
  echo "assets/icons/mics.icns (iconutil)"
elif command -v magick >/dev/null 2>&1; then
  magick assets/icons/png/mics-16.png assets/icons/png/mics-32.png \
         assets/icons/png/mics-64.png assets/icons/png/mics-128.png \
         assets/icons/png/mics-256.png assets/icons/png/mics-512.png \
         assets/icons/png/mics-1024.png assets/icons/mics.icns
  echo "assets/icons/mics.icns (ImageMagick)"
else
  echo "warning: no iconutil or ImageMagick; assets/icons/mics.icns not" >&2
  echo "         regenerated. The committed copy is unchanged." >&2
fi
