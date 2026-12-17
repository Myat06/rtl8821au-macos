#!/bin/bash
# Build "Wi-Fi TP-Link.app" (next to this project) from gui/WiFi-TPLink.applescript.
cd "$(dirname "$0")/.." || exit 1
sed "s|__PROJECT__|$(pwd)|" gui/WiFi-TPLink.applescript > /tmp/wifi-tplink-src.applescript
rm -rf "Wi-Fi TP-Link.app"
osacompile -o "Wi-Fi TP-Link.app" /tmp/wifi-tplink-src.applescript && echo "Built: $(pwd)/Wi-Fi TP-Link.app (drag it to Applications or the Dock)"
