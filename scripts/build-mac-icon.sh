#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
app_path="${1:?app path is required}"
iconset_dir="${app_path}/Contents/Resources/MoonlightCompanion.iconset"
icon_path="${app_path}/Contents/Resources/MoonlightCompanion.icns"
svg_path="${repo_dir}/assets/MoonlightCompanion.svg"

rm -rf "$iconset_dir" "$icon_path"
mkdir -p "$iconset_dir"
for size in 16 32 128 256 512; do
  rsvg-convert -w "$size" -h "$size" "$svg_path" -o "${iconset_dir}/icon_${size}x${size}.png"
  rsvg-convert -w "$((size * 2))" -h "$((size * 2))" "$svg_path" -o "${iconset_dir}/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$iconset_dir" -o "$icon_path"
rm -rf "$iconset_dir"
