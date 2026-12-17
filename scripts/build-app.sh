#!/bin/bash
# Build the self-contained menu bar app "Wi-Fi TP-Link.app": the Swift UI plus the
# scan and alfa-netd binaries and libusb, all inside the bundle (no project folder
# or Homebrew needed at run time). Ad-hoc signed, for use on this Mac.
set -e
cd "$(dirname "$0")/.."
make scan alfa-netd >/dev/null
APP="Wi-Fi TP-Link.app"; C="$APP/Contents"; R="$C/Resources"
rm -rf "$APP"; mkdir -p "$C/MacOS" "$R"
swiftc -O -o "$C/MacOS/WiFiTPLink" gui/WiFiTPLink.swift
cp scan alfa-netd scripts/wifi-gui-run.sh "$R/"
ICONSET=$(mktemp -d)/AppIcon.iconset
swift gui/make-icon.swift "$ICONSET" && iconutil -c icns "$ICONSET" -o "$R/AppIcon.icns"
LIB=$(otool -L alfa-netd | awk '/libusb/ {print $1}')
cp "$LIB" "$R/libusb-1.0.0.dylib"; chmod 755 "$R/libusb-1.0.0.dylib"
install_name_tool -id @executable_path/libusb-1.0.0.dylib "$R/libusb-1.0.0.dylib" 2>/dev/null
for b in scan alfa-netd; do install_name_tool -change "$LIB" @executable_path/libusb-1.0.0.dylib "$R/$b" 2>/dev/null; done
cat > "$C/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Wi-Fi TP-Link</string>
  <key>CFBundleIdentifier</key><string>local.wifi-tplink</string>
  <key>CFBundleExecutable</key><string>WiFiTPLink</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
for f in "$R/libusb-1.0.0.dylib" "$R/scan" "$R/alfa-netd"; do codesign -f -s - "$f" 2>/dev/null; done
codesign -f -s - "$APP" 2>/dev/null
echo "Built: $(pwd)/$APP"
