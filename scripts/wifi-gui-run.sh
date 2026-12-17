#!/bin/sh
# Root helper for the Mac app: run alfa-netd with the passphrase from a temp file.
# The daemon itself stops (restoring routing and Apple Wi-Fi) when the STOP file appears.
# Installed next to alfa-netd in /usr/local/libexec/tplink-wifi by the app.
#   wifi-gui-run.sh <ssid> <psk-file> <stop-file>
SSID=$1 PSK=$2 STOP=$3
cd "$(dirname "$0")" || exit 1
( sleep 3; rm -f "$PSK" ) &
./alfa-netd "$SSID" --default --psk-stdin --stop-file "$STOP" < "$PSK"
rm -f "$STOP" "$PSK"
