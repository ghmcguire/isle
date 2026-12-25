#!/bin/bash
# ./build.sh          build dist/Isle.app
# ./build.sh install  also copy to /Applications and relaunch
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=dist/Isle.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/Isle "$APP/Contents/MacOS/Isle"
strip -x "$APP/Contents/MacOS/Isle"
mkdir -p "$APP/Contents/Resources"
cp assets/Isle.icns "$APP/Contents/Resources/"
cp media/nowplaying.pl "$APP/Contents/Resources/"
clang -dynamiclib -fobjc-arc -Os -arch arm64e -arch arm64 -framework AppKit media/nowplaying.m -o "$APP/Contents/Resources/libnowplaying.dylib"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.gabemcg.isle</string>
  <key>CFBundleName</key><string>Isle</string>
  <key>CFBundleIconFile</key><string>Isle</string>
  <key>CFBundleExecutable</key><string>Isle</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Isle finds or closes your meeting tab.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Isle shows your recent downloads in the notch.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Isle shows the battery of headphones when they connect.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Isle connects to Home Assistant.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
codesign --force --sign "${IDENTITY:--}" "$APP/Contents/Resources/libnowplaying.dylib"
codesign --force --sign "${IDENTITY:--}" "$APP"
echo "Built $APP"
if [ "${1:-}" = install ]; then
  pkill -x Isle || true
  while pgrep -x Isle >/dev/null; do sleep 0.2; done   # opening while it quits fails with error -600
  rm -rf /Applications/Isle.app
  cp -R "$APP" /Applications/Isle.app
  sleep 0.5
  open /Applications/Isle.app
  echo "Installed and launched"
fi
