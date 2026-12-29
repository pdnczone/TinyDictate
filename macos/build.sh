#!/usr/bin/env bash
set -euo pipefail
APP_SRC="$(cd "$(dirname "$0")" && pwd)"
BASE="$(dirname "$APP_SRC")"
BACKEND="$BASE/backend"
MODELS="$BASE/models"
TARGET="$BASE/build/TinyDictate.app"
[[ "${1:---staging}" == --staging ]] || { echo "usage: build.sh [--staging]" >&2; exit 64; }
(cd "$BASE" && shasum -a 256 -c scripts/models.sha256)

# Everything is built aside; the target is replaced only after the last step succeeds.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tinydictate.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
BUNDLE="$WORK/TinyDictate.app"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources/models"

echo "==> Rust Backend"
(cd "$BACKEND" && MACOSX_DEPLOYMENT_TARGET=13.0 cargo build --target aarch64-apple-darwin --locked --offline --release)

echo "==> Icon"
swiftc "$APP_SRC/generate_icon.swift" -o "$WORK/generate_icon"
"$WORK/generate_icon" "$BUNDLE/Contents/Resources/AppIcon.icns"

echo "==> Compile"
swiftc -O \
  -target "arm64-apple-macosx13.0" \
  -module-name TinyDictate \
  -import-objc-header "$BACKEND/include/tinydictate_core.h" \
  "$BACKEND/TinyASREngine.swift" "$APP_SRC"/Core/*.swift \
  "$APP_SRC"/UI/*.swift \
  "$APP_SRC/AppDelegate.swift" \
  "$APP_SRC/main.swift" \
  "$BACKEND/target/aarch64-apple-darwin/release/libtinydictate_core.a" \
  -framework Cocoa \
  -framework SwiftUI \
  -framework AVFoundation \
  -framework AudioToolbox \
  -framework CoreAudio \
  -framework Carbon \
  -framework ApplicationServices \
  -lpthread -lm \
  -o "$BUNDLE/Contents/MacOS/TinyDictate"

echo "==> Bundle Models"
for f in fa.tzf en-fa.tzf silero_vad.onnx tinypar.tpar tinylid.bin; do
  cp "$MODELS/$f" "$BUNDLE/Contents/Resources/models/$f"
done

cat << 'PLIST' > "$BUNDLE/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>TinyDictate</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.pdnc.tinydictate</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>TinyDictate</string>
    <key>CFBundleDisplayName</key>
    <string>TinyDictate</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>TinyDictate turns your speech into text on this Mac. Audio never leaves it.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST
plutil -lint -s "$BUNDLE/Contents/Info.plist"

echo "==> Sign"
codesign --force --deep --sign - -r='designated => identifier "com.pdnc.tinydictate"' "$BUNDLE"
codesign --verify --deep --strict "$BUNDLE"

mkdir -p "$(dirname "$TARGET")"
rm -rf "$TARGET"
ditto "$BUNDLE" "$TARGET"
echo "Built and signed: $TARGET"
ls -lh "$TARGET/Contents/MacOS/TinyDictate" "$TARGET/Contents/Resources/AppIcon.icns"
du -sh "$TARGET"
