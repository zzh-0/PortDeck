#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESOURCE_DIR="$ROOT_DIR/Sources/PortDeck/Resources"
MASTER_ICON="$RESOURCE_DIR/AppIcon.png"
ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"

trap '/bin/rm -rf "$(dirname "$ICONSET_DIR")"' EXIT

/bin/mkdir -p "$RESOURCE_DIR" "$ICONSET_DIR"
/usr/bin/swift "$ROOT_DIR/script/generate_app_icon.swift" "$MASTER_ICON"

for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" "$MASTER_ICON" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
    double_size=$((size * 2))
    /usr/bin/sips -z "$double_size" "$double_size" "$MASTER_ICON" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
done

/usr/bin/iconutil -c icns "$ICONSET_DIR" -o "$RESOURCE_DIR/AppIcon.icns"
echo "Generated $RESOURCE_DIR/AppIcon.icns"
