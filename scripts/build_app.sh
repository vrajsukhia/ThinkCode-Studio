#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ThinkCode Studio"
BUNDLE_DIR="$ROOT_DIR/build/${APP_NAME}.app"
CONTENTS_DIR="$BUNDLE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICONSET_DIR="$ROOT_DIR/build/AppIcon.iconset"

cd "$ROOT_DIR"

# Prefer MacOSX26.5.sdk when CommandLineTools lacks SwiftUIMacros plugin from macOS 27 SDK
SDK_ARGS=()
if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk" ] && [ ! -f "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
    echo "==> Using MacOSX26.5.sdk for CommandLineTools SwiftUI compatibility..."
    SDK_ARGS=(--sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk)
fi

echo "==> Building ThinkCodeStudio (release)..."
swift build -c release "${SDK_ARGS[@]}"

BIN_PATH="$(swift build -c release "${SDK_ARGS[@]}" --show-bin-path)/ThinkCodeStudio"
if [ ! -f "$BIN_PATH" ] && [ -f "$ROOT_DIR/.build/out/Products/Release/ThinkCodeStudio" ]; then
    BIN_PATH="$ROOT_DIR/.build/out/Products/Release/ThinkCodeStudio"
fi
if [ ! -f "$BIN_PATH" ]; then
    echo "ERROR: Compiled binary not found at $BIN_PATH"
    exit 1
fi

echo "==> Packaging ${APP_NAME}.app..."
rm -rf "$BUNDLE_DIR" "$ICONSET_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/ThinkCodeStudio"
chmod +x "$MACOS_DIR/ThinkCodeStudio"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

echo "==> Generating macOS AppIcon.icns..."
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR"
if ! iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" 2>/dev/null; then
    python3 - "$ICONSET_DIR" "$RESOURCES_DIR/AppIcon.icns" <<'PY'
import struct, os, sys
iconset, dest = sys.argv[1], sys.argv[2]
types = [
    ("icp4", "icon_16x16.png"), ("icp5", "icon_32x32.png"), ("icp6", "icon_32x32@2x.png"),
    ("ic07", "icon_128x128.png"), ("ic08", "icon_256x256.png"), ("ic09", "icon_512x512.png"),
    ("ic10", "icon_512x512@2x.png"), ("ic11", "icon_16x16@2x.png"), ("ic12", "icon_32x32@2x.png"),
    ("ic13", "icon_128x128@2x.png"), ("ic14", "icon_256x256@2x.png"),
]
chunks = bytearray()
for ostype, fname in types:
    data = open(os.path.join(iconset, fname), "rb").read()
    chunks += ostype.encode("ascii") + struct.pack(">I", len(data) + 8) + data
open(dest, "wb").write(b"icns" + struct.pack(">I", len(chunks) + 8) + chunks)
PY
fi
rm -rf "$ICONSET_DIR"

echo "==> Ad-hoc code signing..."
codesign --force --deep --sign - --entitlements "$ROOT_DIR/Resources/ThinkCodeStudio.entitlements" "$BUNDLE_DIR"

echo "==> Done! App bundle created at:"
echo "    $BUNDLE_DIR"
