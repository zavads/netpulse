#!/bin/zsh
# Builds a universal (Apple Silicon + Intel) NetPulse.app into ~/Applications.
set -e
cd "$(dirname "$0")"

swift build -c release --arch arm64 --arch x86_64
BIN=".build/apple/Products/Release/NetPulse"
APP="$HOME/Applications/NetPulse.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>NetPulse</string>
    <key>CFBundleDisplayName</key><string>NetPulse</string>
    <key>CFBundleIdentifier</key><string>com.zavads.netpulse</string>
    <key>CFBundleVersion</key><string>1.1</string>
    <key>CFBundleShortVersionString</key><string>1.1</string>
    <key>CFBundleExecutable</key><string>NetPulse</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSLocationWhenInUseUsageDescription</key><string>NetPulse needs Location access only to read the name of the current Wi-Fi network (a macOS requirement). No location data is collected or stored.</string>
    <key>NSLocationUsageDescription</key><string>NetPulse needs Location access only to read the name of the current Wi-Fi network (a macOS requirement). No location data is collected or stored.</string>
    <key>NSHumanReadableCopyright</key><string>© 2026</string>
</dict>
</plist>
PLIST
cp "$BIN" "$APP/Contents/MacOS/NetPulse"
codesign --force -s - "$APP" 2>/dev/null || true
echo "Готово: $APP"
