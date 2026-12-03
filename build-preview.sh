#!/usr/bin/env bash
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT_DIR="$PROJECT_DIR/dist"
APP_PATH="$OUTPUT_DIR/FramePin.app"
DMG_STAGING="$PROJECT_DIR/.build/dmg-staging"
ICON_WORK="$PROJECT_DIR/.build/icon-build"
DESKTOP_DMG="$HOME/Desktop/FramePin.dmg"
SDK_PATH="${DIGIN_SDK_PATH:-/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk}"
BUILD_CACHE="$PROJECT_DIR/.build/swift-cache"
CLANG_CACHE="$PROJECT_DIR/.build/clang-cache"
mkdir -p "$OUTPUT_DIR" "$BUILD_CACHE" "$CLANG_CACHE" "$ICON_WORK"

export SDKROOT="$SDK_PATH"
export CLANG_MODULE_CACHE_PATH="$CLANG_CACHE"
export SWIFTPM_MODULECACHE_OVERRIDE="$BUILD_CACHE"

cd "$PROJECT_DIR"
swift build \
    -c release \
    --disable-sandbox \
    --sdk "$SDK_PATH"

rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$PROJECT_DIR/.build/release/DIGINFlowLite" "$APP_PATH/Contents/MacOS/DIGINFlowLite"
cp "$PROJECT_DIR/Packaging/Info.plist" "$APP_PATH/Contents/Info.plist"
printf 'APPL????' > "$APP_PATH/Contents/PkgInfo"
chmod +x "$APP_PATH/Contents/MacOS/DIGINFlowLite"

# Generate native FramePin AppIcon.icns
ICON_PNG="$ICON_WORK/FramePin-1024.png"
ICONSET="$ICON_WORK/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
swift "$PROJECT_DIR/scripts/make_icon.swift" "$ICON_PNG"

for size in 16 32 128 256 512; do
    double=$((size * 2))
    sips -z "$size" "$size" "$ICON_PNG" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" "$ICON_PNG" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP_PATH/Contents/Resources/AppIcon.icns"

codesign --force --deep --sign - "$APP_PATH"

rm -rf "$DMG_STAGING" "$DESKTOP_DMG" "$HOME/Desktop/DIGIN Flow Lite.dmg"
mkdir -p "$DMG_STAGING"
ditto "$APP_PATH" "$DMG_STAGING/FramePin.app"
ln -s /Applications "$DMG_STAGING/Applications"
hdiutil create \
    -volname "FramePin" \
    -srcfolder "$DMG_STAGING" \
    -ov \
    -format UDZO \
    "$DESKTOP_DMG" >/dev/null
rm -rf "$DMG_STAGING"

echo "Built App: $APP_PATH"
echo "Built DMG: $DESKTOP_DMG"
