#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="$ROOT/native-src"
OUT="${1:-$ROOT/电商批量抠图.app}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$SRC/Info.plist" "$OUT/Contents/Info.plist"
cp "$SRC/AppIcon.icns" "$OUT/Contents/Resources/AppIcon.icns"

clang -fobjc-arc -c "$SRC/VisionBridge.m" -I "$SRC" -o "$TMP/VisionBridge.o"
swiftc -parse-as-library -O \
  -import-objc-header "$SRC/Bridging.h" -I "$SRC" \
  -o "$OUT/Contents/MacOS/电商批量抠图" \
  "$SRC/App.swift" "$SRC/Models.swift" "$SRC/CutoutEngine.swift" \
  "$SRC/BatchStore.swift" "$SRC/ContentView.swift" \
  "$TMP/VisionBridge.o" \
  -framework SwiftUI -framework AppKit -framework Vision \
  -framework CoreVideo -framework CoreGraphics -framework ImageIO \
  -framework UniformTypeIdentifiers

codesign --force --deep --sign - "$OUT"
echo "Built: $OUT"
