#!/bin/sh
# Root helper for the Mac app: run alfa-netd with the passphrase from a temp file,
# stop it (restoring routing and Apple Wi-Fi) when the STOP file appears.
# Installed next to alfa-netd in /usr/local/libexec/tplink-wifi by the app.
#   wifi-gui-run.sh <ssid> <psk-file> <stop-file>
SSID=$1 PSK=$2 STOP=$3
cd "$(dirname "$0")" || exit 1
./alfa-netd "$SSID" --default --psk-stdin < "$PSK" &
PID=$!
sleep 3; rm -f "$PSK"
while kill -0 "$PID" 2>/dev/null && [ ! -e "$STOP" ]; do sleep 1; done
kill -INT "$PID" 2>/dev/null
wait "$PID"; rm -f "$STOP"
