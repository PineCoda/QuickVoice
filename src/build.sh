#!/bin/sh
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
case "${1:-}" in
    "") if [ -n "${QV_SENSE_DIR:-}" ]; then flavor=lite; sh "$DIR/Sense/check.sh" >&2; else flavor=basic; fi ;;
    --basic) flavor=basic ;;
    --lite) flavor=lite; sh "$DIR/Sense/check.sh" >&2 ;;
    --sense) flavor=sense; sh "$DIR/Sense/check.sh" >&2 ;;
    *) echo "Usage: sh src/build.sh [--lite|--basic|--sense]" >&2; exit 2 ;;
esac
case "${QV_SENSE_REUSE:-0}:$flavor" in
    0:*|1:sense) ;;
    *) echo "QV_SENSE_REUSE=1 is for isolated --sense builds only" >&2; exit 2 ;;
esac
cd "$DIR/.."
mkdir -p build
out=$(mktemp -d "$PWD/build/$flavor.XXXXXX")
APP="$out/QuickVoice Community.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$DIR/../LICENSE" "$APP/Contents/Resources/LICENSE"
xcrun swift "$DIR/make_icon.swift" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleExecutable</key>
  <string>QuickVoice</string>
  <key>CFBundleIdentifier</key>
  <string>org.quickvoice.community</string>
  <key>CFBundleName</key>
  <string>QuickVoice Community</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleShortVersionString</key>
  <string>2.5.27</string>
  <key>CFBundleVersion</key>
  <string>66</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>QuickVoice Community 使用麦克风把语音转换成文字。</string>
  <key>NSBluetoothAlwaysUsageDescription</key>
  <string>QuickVoice Community 使用蓝牙接收小米遥控器的话筒音频。</string>
</dict>
</plist>
EOF

set --
if [ "${QV_SIGNED_RUNTIME:-0}" = 1 ] && [ "$flavor" = lite ]; then set -- -D QV_SIGNED_RUNTIME; fi
for file in "$DIR"/*.swift; do
    case "$file" in */make_icon.swift) continue;; esac
    set -- "$@" "$file"
done
if [ "${QV_SENSE_REUSE:-0}" = 1 ]; then set -- -D QV_SENSE_REUSE "$@"; fi
# Keep optimizations geared toward execution speed. Strip only debug and local symbols.
swiftc -target arm64-apple-macosx26.0 -swift-version 6 -warnings-as-errors -O -whole-module-optimization \
    -Xlinker -dead_strip "$@" -o "$APP/Contents/MacOS/QuickVoice"
/usr/bin/strip -S -x "$APP/Contents/MacOS/QuickVoice"
if [ "$flavor" != basic ]; then sh "$DIR/Sense/build.sh" "$APP" "$flavor" >&2; fi
# Keep the build directory private, but make the installed bundle usable across accounts.
umask 022
find "$APP" -type d -exec chmod 755 {} +
find "$APP" -type f -exec chmod 644 {} +
chmod 755 "$APP/Contents/MacOS/QuickVoice"
if [ "$flavor" != basic ]; then chmod 755 "$APP/Contents/Helpers/QuickVoiceSense"; fi
if [ "$flavor" = sense ]; then chmod 755 "$APP"/Contents/Frameworks/*.dylib; fi
codesign --force --sign - --identifier org.quickvoice.community "$APP"
sh "$DIR/../tools/check-bundle.sh" "$APP"
printf '%s\n' "$APP"
