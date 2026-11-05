#!/bin/sh
# Renders the app icon PNGs from the SVG sources in Design/ (needs rsvg-convert: brew install librsvg).
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/App/Resources/Assets.xcassets/AppIcon.appiconset"
for name in AppIcon AppIcon-dark AppIcon-tinted; do
    rsvg-convert -w 1024 -h 1024 "$root/Design/$name.svg" -o "$out/$name.png"
done
